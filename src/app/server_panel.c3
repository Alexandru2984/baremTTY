<* The list of servers, opened with Ctrl+Shift+S, and the form for one of them. It covers the panes and gets all keys. *>
module bt::app;
import std::math @norecurse, std::collections::list;
import bt::ssh, bt::gfx, bt::text, bt::term, bt::input, bt::config, bt::unicode;

// In cells.
const int PANEL_COLUMNS @private = 76;
const int PANEL_SERVERS @private = 12;
const int PANEL_LABEL @private = 10;
const uint PANEL_HINT @private = 0x8592A4;
const uint PANEL_ERROR @private = 0xFF8A80;

enum PanelView
{
	CLOSED,
	SERVERS,
	FORM,
}

enum FormField : (String label)
{
	NAME    { "Name" },
	ADDRESS { "Address" },
	USER    { "User" },
	PORT    { "Port" },
	KEY     { "Key" },
	COLOR   { "Color" },
}

struct NamedColor @private
{
	String name;
	uint color;
}
const NamedColor[*] SERVER_COLORS @private = {
	{ "none", 0 }, { "red", 0xC94F4F }, { "orange", 0xE08A3C }, { "yellow", 0xE5B454 }, { "green", 0x5FB36B }, { "blue", 0x4FA3E0 }, { "purple", 0xA77BD8 },
};
<* The typed text itself, in the list of what can be chosen. *>
const int TYPED @private = -1;

struct ServerPanel
{
	PanelView view;
	Book book;
	<* What the servers are filtered by, or where to go if there is none. *>
	DString filter;
	<* Positions in the book that fit to the filter, possibly followed by TYPED. *>
	int[] found;
	int found_count;
	int selected;
	<* The first one that is visible. *>
	int first;
	<* The server that is removed if the user asks for it again, or -1. *>
	int removing;

	FormField field;
	<* Of all fields but the color. *>
	DString[FormField::len - 1] texts;
	Server edited;
	bool is_new;
	uint color;
	bool colored;
	<* Private keys of the user, by their path. *>
	String[] keys;

	<* The line that is edited, with what an input method has not finished. *>
	InputText shown;
	DString message;
}

fn void ServerPanel.free(&self)
{
	if (self.view == CLOSED) return;
	self.book.free();
	self.filter.free();
	mem::free(self.found);
	self.message.free();
	self.close_form();
	*self = {};
}

fn void ServerPanel.close_form(&self)
{
	if (self.view != FORM) return;
	foreach (&text : self.texts) text.free();
	foreach (key : self.keys) mem::free(key.ptr);
	mem::free(self.keys);
	self.keys = {};
	self.edited.free();
	self.view = SERVERS;
}

fn bool ServerPanel.active(&self) => self.view != CLOSED;

<* Whether every word of the filter is in the name or the address. *>
fn bool fits(Server* server, String filter) => @pool()
{
	String all = string::tformat("%s %s", server.name, server.destination()).to_lower_tcopy();
	foreach (word : filter.to_lower_tcopy().tsplit(" ", skip_empty: true)) if (!all.contains(word)) return false;
	return true;
}

<* Looks for the servers again after a change. *>
fn void ServerPanel.find(&self)
{
	String filter = self.filter.str_view();
	self.found_count = 0;
	foreach (int i, &server : self.book.servers) if (fits(server, filter)) self.found[self.found_count++] = i;
	Server typed;
	if (ssh::parse_destination(filter, &typed)) self.found[self.found_count++] = TYPED;
	self.selected = 0;
	self.first = 0;
}

fn void ServerPanel.read(&self)
{
	self.book.read();
	mem::free(self.found);
	self.found = mem::new_array(int, self.book.servers.len + 1);
	self.find();
}

<* The one that would be connected to. The parts of a typed one are slices of the filter. *>
fn bool ServerPanel.chosen(&self, Server* server)
{
	if (!self.found_count) return false;
	int index = self.found[self.selected];
	if (index != TYPED)
	{
		*server = self.book.servers[index];
		return true;
	}
	*server = {};
	if (!ssh::parse_destination(self.filter.str_view(), server)) return false;
	server.name = server.address;
	return true;
}

fn void ServerPanel.select(&self, int index)
{
	if (!self.found_count) return;
	self.selected = math::clamp(index, 0, self.found_count - 1);
}

macro void ServerPanel.say(&self, String format, args...)
{
	self.message.clear();
	self.message.appendf(format, ...args);
}

// ---- Opening and closing ----

fn void TerminalApp.open_servers(&self)
{
	ServerPanel* panel = &self.servers;
	if (panel.active()) return;
	self.end_drag();
	self.hide_notice();
	self.preedit = {};
	panel.view = SERVERS;
	panel.removing = -1;
	panel.filter.init(mem);
	panel.message.init(mem);
	panel.read();
	// Most often it is about the server that is already there.
	Connection* here = self.tab.pane.connection;
	foreach (int i, index : here ? panel.found[:panel.found_count] : {}) if (panel.book.servers[index].name == here.name) panel.select(i);
	self.panel_changed();
}

fn void TerminalApp.close_servers(&self)
{
	if (!self.servers.active()) return;
	self.servers.free();
	self.point_to(self.pane_at_pointer());
	self.window.set_cursor("default");
	self.layout_changed = self.frame();
	self.window.request_redraw();
}

<* The text that keys change, or null. *>
fn DString* ServerPanel.edits(&self)
{
	if (self.view == SERVERS) return &self.filter;
	return self.view == FORM && self.field != COLOR ? &self.texts[self.field.ordinal] : null;
}

<* Has to follow every change. What an input method has not finished is empty most of the time. *>
fn void TerminalApp.panel_changed(&self, String unfinished = "", int begin = 0, int end = 0) => @pool()
{
	ServerPanel* panel = &self.servers;
	DString* text = panel.edits();
	if (text)
	{
		int length = (int)text.len();
		panel.shown.set(text.str_view().tconcat(unfinished), length + math::max(begin, 0), length + math::max(end, 0), self.tab.pane.terminal.ambiguous_width);
	}
	else
	{
		panel.shown = {};
	}
	self.layout_changed = self.frame();
	self.window.request_redraw();
}

fn void TerminalApp.panel_text(&self, String text)
{
	ServerPanel* panel = &self.servers;
	DString* target = panel.edits();
	panel.removing = -1;
	if (!target) return;
	foreach (c : text)
	{
		// Only the first line of pasted text.
		if (c == '\n' || c == '\r') break;
		if (c >= ' ' && c != 0x7F && target.len() < MAX_INPUT_TEXT) target.append_char(c);
	}
	panel.message.clear();
	if (panel.view == SERVERS) panel.find();
	self.panel_changed();
}

// ---- Keys ----

fn void TerminalApp.panel_key(&self, KeyEvent* event)
{
	ServerPanel* panel = &self.servers;
	if (!event.pressed) return;
	Modifiers held = event.modifiers;
	bool command = held.ctrl && !held.alt && !held.logo;
	bool letters = command && held.shift;
	switch (event.keysym)
	{
		case 's':
		case 'S':
			if (!letters) break;
			if (!event.repeated) self.close_servers();
			return;
		case 'v':
		case 'V':
			if (!letters) break;
			self.window.request_paste();
			return;
		case input::KEY_INSERT:
			if (held.shift) self.window.request_paste();
			return;
		case input::KEY_BACKSPACE:
			DString* text = panel.edits();
			if (!text) return;
			if (panel.shown.remove_last(text) && panel.view == SERVERS) panel.find();
			panel.removing = -1;
			panel.message.clear();
			self.panel_changed();
			return;
		default:
			break;
	}
	bool done = panel.view == SERVERS ? self.server_key(event, command) : self.form_key(event);
	if (done || held.ctrl || held.alt || held.logo) return;
	String text = event.text();
	if (text.len && text[0] >= ' ' && text[0] != 0x7F) self.panel_text(text);
}

<* Returns whether the key means something in the list. *>
fn bool TerminalApp.server_key(&self, KeyEvent* event, bool command)
{
	ServerPanel* panel = &self.servers;
	bool shift = event.modifiers.shift;
	int removing = panel.removing;
	panel.removing = -1;
	switch (event.keysym)
	{
		case input::KEY_ESCAPE:
			self.close_servers();
			return true;
		case input::KEY_RETURN:
		case input::KEY_KP_ENTER:
			if (!event.repeated) self.connect_chosen(IN_TAB);
			return true;
		case input::KEY_UP:
		case input::KEY_KP_UP:
			panel.select(panel.selected - 1);
		case input::KEY_DOWN:
		case input::KEY_KP_DOWN:
			panel.select(panel.selected + 1);
		case input::KEY_PAGE_UP:
		case input::KEY_KP_PAGE_UP:
			panel.select(panel.selected - PANEL_SERVERS + 1);
		case input::KEY_PAGE_DOWN:
		case input::KEY_KP_PAGE_DOWN:
			panel.select(panel.selected + PANEL_SERVERS - 1);
		case input::KEY_HOME:
			panel.select(0);
		case input::KEY_END:
			panel.select(panel.found_count - 1);
		case input::KEY_DELETE:
		case input::KEY_KP_DELETE:
			if (!event.repeated) self.remove_chosen(removing);
			return true;
		case 'o':
		case 'O':
			if (!command || !shift) return false;
			if (!event.repeated) self.connect_chosen(AT_THE_RIGHT);
			return true;
		case 'e':
		case 'E':
			if (!command || event.repeated) return false;
			if (shift)
			{
				self.connect_chosen(BELOW);
			}
			else
			{
				self.edit_chosen();
			}
			return true;
		case 'n':
		case 'N':
			if (!command || event.repeated) return false;
			self.add_server();
			return true;
		default:
			return false;
	}
	panel.message.clear();
	self.panel_changed();
	return true;
}

fn void TerminalApp.connect_chosen(&self, Where place) => @pool()
{
	ServerPanel* panel = &self.servers;
	Server chosen;
	if (!panel.chosen(&chosen)) return;
	Server server = chosen.copy(tmem);
	bool ask_alive = panel.book.ask_alive;
	self.close_servers();
	self.connect(&server, ask_alive, place);
}

<* The first time only asks. *>
fn void TerminalApp.remove_chosen(&self, int removing) => @pool()
{
	ServerPanel* panel = &self.servers;
	if (!panel.found_count) return;
	int index = panel.found[panel.selected];
	if (index == TYPED) return;
	Server* server = &panel.book.servers[index];
	if (!server.own)
	{
		panel.say("%s is in the configuration of ssh, which is not changed here.", server.name);
	}
	else if (removing != index)
	{
		panel.removing = index;
		panel.say(server.by_name ? "Press Delete again to forget the color of %s." : "Press Delete again to remove %s.", server.name);
	}
	else
	{
		String problem;
		String name = server.name.tcopy();
		if (catch ssh::change_file(name, null, &problem))
		{
			panel.say("servers.toml cannot be written: %s", problem);
		}
		else
		{
			int selected = panel.selected;
			panel.read();
			panel.select(selected);
			panel.say("%s was removed.", name);
		}
	}
	self.panel_changed();
}

// ---- The form ----

<* @param server : "What is already known. Its texts are copied" *>
fn void TerminalApp.open_form(&self, Server* server, bool is_new)
{
	ServerPanel* panel = &self.servers;
	panel.view = FORM;
	panel.is_new = is_new;
	panel.edited = server.copy(mem);
	panel.color = server.color;
	panel.colored = server.colored;
	foreach (&text : panel.texts) text.init(mem);
	panel.texts[FormField.NAME.ordinal].append_string(server.name);
	panel.texts[FormField.ADDRESS.ordinal].append_string(server.address);
	panel.texts[FormField.USER.ordinal].append_string(server.user);
	if (server.port) panel.texts[FormField.PORT.ordinal].appendf("%d", server.port);
	panel.texts[FormField.KEY.ordinal].append_string(server.key);
	@pool()
	{
		String[] keys = ssh::find_keys();
		panel.keys = mem::new_array(String, keys.len);
		foreach (i, key : keys) panel.keys[i] = key.copy(mem);
	};
	panel.field = server.by_name ? COLOR : is_new && server.address.len ? NAME : is_new ? ADDRESS : NAME;
	panel.message.clear();
	self.panel_changed();
}

<* A new server begins with what was typed, or with the one that somebody has just reached by typing. *>
fn void TerminalApp.add_server(&self) => @pool()
{
	ServerPanel* panel = &self.servers;
	Server server;
	String typed = panel.filter.str_view().trim();
	Login login;
	if (typed.len)
	{
		// A single word is more often a name.
		bool parsed = ssh::parse_destination(typed, &server);
		if (!parsed || server.address == typed && !typed.contains_char('.') && !typed.contains_char(':')) server = { .name = typed };
	}
	else if (self.tab.pane.typed_login(&login))
	{
		server = login.server;
		server.name = "";
		server.by_name = false;
	}
	self.open_form(&server, true);
}

fn void TerminalApp.edit_chosen(&self) => @pool()
{
	ServerPanel* panel = &self.servers;
	if (!panel.found_count) return;
	if (panel.found[panel.selected] == TYPED)
	{
		self.add_server();
		return;
	}
	Server server = panel.book.servers[panel.found[panel.selected]];
	self.open_form(&server, false);
}

<* Of what `ssh` has in its configuration, only the color can be chosen. *>
fn void ServerPanel.step_field(&self, int step)
{
	if (self.edited.by_name) return;
	int count = (int)FormField::len;
	int next = (self.field.ordinal + step + count) % count;
	self.field = FormField::from_ordinal(next);
}

<* Goes through the keys that were found, and through the colors. Between the last and the first one is none. *>
fn void ServerPanel.step_choice(&self, int step)
{
	if (self.field == KEY)
	{
		DString* text = &self.texts[FormField.KEY.ordinal];
		int count = (int)self.keys.len + 1;
		int position;
		foreach (int i, key : self.keys) if (text.str_view() == key) position = i + 1;
		position = (position + step + count) % count;
		text.clear();
		if (position) text.append_string(self.keys[position - 1]);
		return;
	}
	int count = SERVER_COLORS.len;
	int position;
	foreach (int i, &named : SERVER_COLORS) if (self.colored && i && named.color == self.color) position = i;
	position = (position + step + count) % count;
	self.colored = position > 0;
	self.color = SERVER_COLORS[position].color;
}

fn bool TerminalApp.form_key(&self, KeyEvent* event)
{
	ServerPanel* panel = &self.servers;
	switch (event.keysym)
	{
		case input::KEY_ESCAPE:
			panel.close_form();
			panel.message.clear();
		case input::KEY_RETURN:
		case input::KEY_KP_ENTER:
			if (!event.repeated) self.save_form();
		case input::KEY_TAB:
		case input::KEY_DOWN:
		case input::KEY_KP_DOWN:
			panel.step_field(1);
		case input::KEY_BACK_TAB:
		case input::KEY_UP:
		case input::KEY_KP_UP:
			panel.step_field(-1);
		case input::KEY_LEFT:
		case input::KEY_KP_LEFT:
		case input::KEY_RIGHT:
		case input::KEY_KP_RIGHT:
			if (panel.field != KEY && panel.field != COLOR) return true;
			panel.step_choice(event.keysym == input::KEY_RIGHT || event.keysym == input::KEY_KP_RIGHT ? 1 : -1);
		default:
			return false;
	}
	self.panel_changed();
	return true;
}

<* Makes a server of what was entered. Its texts are in temporary memory. Otherwise says what is wrong, in the field that has to be changed. *>
fn bool ServerPanel.entered(&self, Server* server)
{
	*server = { .own = true, .color = self.color, .colored = self.colored };
	if (self.edited.by_name)
	{
		server.name = self.edited.name;
		server.by_name = true;
		return true;
	}
	String[FormField::len - 1] texts;
	foreach (i, &text : self.texts) texts[i] = text.str_view().trim();
	String address = texts[FormField.ADDRESS.ordinal];
	if (!address.len || !ssh::parse_destination(address, server))
	{
		self.field = ADDRESS;
		self.say(address.len ? "This is not an address like example.org or 203.0.113.7." : "The address is missing.");
		return false;
	}
	String user = texts[FormField.USER.ordinal];
	if (user.len)
	{
		if (!ssh::valid_user(user))
		{
			self.field = USER;
			self.say("This cannot be the name of a user.");
			return false;
		}
		server.user = user;
	}
	String port = texts[FormField.PORT.ordinal];
	if (port.len)
	{
		int? number = ssh::read_port(port);
		if (catch number)
		{
			self.field = PORT;
			self.say("The port is a number from 1 to 65535.");
			return false;
		}
		server.port = number;
	}
	server.key = texts[FormField.KEY.ordinal];
	String wrong = server.key.len ? ssh::key_problem(server.key) : "";
	if (wrong.len)
	{
		self.field = KEY;
		self.say("%s", wrong);
		return false;
	}
	server.name = texts[FormField.NAME.ordinal];
	if (!server.name.len) server.name = server.address;
	int same = ssh::find(self.book.servers, server.name);
	bool taken = same >= 0 && (self.is_new || server.name != self.edited.name);
	if (taken || !ssh::valid_name(server.name))
	{
		self.field = NAME;
		self.say(taken ? "There already is a server with this name." : "The name is too long.");
		return false;
	}
	return true;
}

fn void TerminalApp.save_form(&self) => @pool()
{
	ServerPanel* panel = &self.servers;
	Server server;
	if (!panel.entered(&server)) return;
	String problem;
	if (catch ssh::change_file(panel.is_new ? "" : panel.edited.name, &server, &problem))
	{
		panel.say("servers.toml cannot be written: %s", problem);
		return;
	}
	server = server.copy(tmem);
	panel.close_form();
	panel.filter.clear();
	panel.read();
	foreach (int i, index : panel.found[:panel.found_count]) if (panel.book.servers[index].name == server.name) panel.select(i);
	panel.say("%s was saved.", server.name);
}

// ---- Places and drawing ----

struct PanelPlace
{
	Rect area;
	int left;
	int top;
	int columns;
	int rows;
}

<* Above the middle of the window. In a small one not all rows have room. *>
fn PanelPlace View.panel_place(&self, int rows)
{
	Rect whole = self.whole.area;
	int margin = self.scale.pixels(8);
	int columns = math::clamp((whole.width - 2 * margin) / self.cell_width, 1, PANEL_COLUMNS);
	rows = math::clamp((whole.height - 2 * margin) / self.cell_height, 1, rows);
	int width = columns * self.cell_width + 2 * margin;
	int height = rows * self.cell_height + 2 * margin;
	int x = whole.x + math::max((whole.width - width) / 2, 0);
	int y = whole.y + math::max((whole.height - height) / 3, 0);
	return { { x, y, width, height }, x + margin, y + margin, columns, rows };
}

<* The list keeps its size while it is filtered. *>
fn PanelPlace TerminalApp.panel_place(&self)
{
	ServerPanel* panel = &self.servers;
	if (panel.view == FORM) return self.view.panel_place((int)FormField::len + 2);
	return self.view.panel_place(math::clamp((int)panel.book.servers.len + 1, 3, PANEL_SERVERS) + 2);
}

fn int PanelPlace.row_at(&self, View* view, double y) => y < self.top ? -1 : (int)(y - self.top) / view.cell_height;

<* One line of text in a row of the panel. *>
fn void View.panel_label(&self, Canvas* canvas, PanelPlace* place, int row, int column, String text, uint color, int columns = int::max, FontStyle style = REGULAR)
{
	columns = math::min(columns, place.columns - column);
	if (row >= place.rows || columns < 1) return;
	draw_label(self, canvas, text, place.left + column * self.cell_width, place.top + row * self.cell_height, columns, style, color);
}

<* The text that is edited, with its caret. *>
fn void TerminalApp.draw_panel_field(&self, Framebuffer* target, PanelPlace* place, int row, int column)
{
	View* view = &self.view;
	int columns = place.columns - column;
	if (row >= place.rows || columns < 1) return;
	Rect area = gfx::clip({ place.left + column * view.cell_width, place.top + row * view.cell_height, columns * view.cell_width, view.cell_height }, target.width, target.height);
	if (!area.width || !area.height) return;
	Framebuffer strip = { &target.row(area.y)[area.x], area.width, area.height, target.stride };
	Canvas canvas = { &strip, view.kernels };
	InputText* text = &self.servers.shown;
	TextLook look = { .color = STATUS_TEXT, .background = STATUS_BACKGROUND, .marked = view.selection_color, .caret = self.tab.pane.terminal.palette.cursor };
	view.draw_text(&canvas, text, text.place(0, columns), columns, look);
}

fn void TerminalApp.draw_panel(&self, Framebuffer* target) => @pool()
{
	ServerPanel* panel = &self.servers;
	View* view = &self.view;
	PanelPlace place = self.panel_place();
	Canvas canvas = { target, view.kernels };
	int line = view.line_width();
	canvas.fill_rect(place.area, TITLE_BACKGROUND);
	canvas.outline(place.area, TAB_ACCENT, line);
	String hint;
	if (panel.view == FORM)
	{
		self.draw_form(target, &canvas, &place);
		hint = "Enter saves   Tab next   Esc back";
		if (panel.field == KEY || panel.field == COLOR) hint = "Enter saves   Tab next   ←/→ choose   Esc back";
		if (panel.edited.by_name) hint = "Enter saves   ←/→ choose   Esc back   The rest is for ssh to know.";
	}
	else
	{
		self.draw_servers(target, &canvas, &place);
		hint = "Enter tab   Ctrl+Shift+O/E pane   Ctrl+N new   Ctrl+E edit   Del remove";
	}
	int last = place.rows - 1;
	if (last < 1) return;
	if (panel.message.len())
	{
		view.panel_label(&canvas, &place, last, 1, panel.message.str_view(), TAB_BELL);
	}
	else if (panel.view == SERVERS && panel.book.problems.len)
	{
		view.panel_label(&canvas, &place, last, 1, panel.book.problems.tsplit("\n")[0], PANEL_ERROR);
	}
	else
	{
		view.panel_label(&canvas, &place, last, 1, hint, PANEL_HINT);
	}
}

const String SERVER_LABEL @private = " Server: ";

fn void TerminalApp.draw_servers(&self, Framebuffer* target, Canvas* canvas, PanelPlace* place)
{
	ServerPanel* panel = &self.servers;
	View* view = &self.view;
	canvas.fill_rect({ place.left, place.top, place.columns * view.cell_width, view.cell_height }, STATUS_BACKGROUND);
	view.panel_label(canvas, place, 0, 0, SERVER_LABEL, STATUS_TEXT);
	self.draw_panel_field(target, place, 0, (int)SERVER_LABEL.len);
	int visible = place.rows - 2;
	if (visible < 1) return;
	if (!panel.found_count)
	{
		bool none = !panel.book.servers.len;
		view.panel_label(canvas, place, 1, 1, none ? "There are none in ~/.ssh/config, and none were added here." : "None is called like this.", TITLE_TEXT);
		view.panel_label(canvas, place, 2, 1, visible > 1 ? "Type user@address to connect, or press Ctrl+N to add one." : "", TITLE_TEXT);
		return;
	}
	// The selected one stays visible.
	panel.first = math::clamp(panel.first, math::max(panel.selected - visible + 1, 0), panel.selected);
	int names;
	foreach (&server : panel.book.servers) names = math::max(names, title_cells(server.name));
	names = math::min(names, place.columns * 2 / 5);
	for (int i = panel.first; i < panel.found_count && i < panel.first + visible; i++)
	{
		int row = 1 + i - panel.first;
		int y = place.top + row * view.cell_height;
		bool selected = i == panel.selected;
		if (selected) canvas.fill_rect({ place.left, y, place.columns * view.cell_width, view.cell_height }, view.selection_color);
		uint color = selected ? 0xFFFFFF : TITLE_TEXT;
		int index = panel.found[i];
		if (index == TYPED)
		{
			view.panel_label(canvas, place, row, 1, string::tformat("Connect to %s", panel.filter.str_view().trim()), color);
			continue;
		}
		Server* server = &panel.book.servers[index];
		if (server.colored) canvas.fill_rect({ place.left, y, view.cell_width / 2, view.cell_height }, server.color);
		view.panel_label(canvas, place, row, 1, server.name, color, names, BOLD);
		uint dim = selected ? TITLE_TEXT : PANEL_HINT;
		// Those of `ssh` are marked, because they cannot be changed here.
		int end = server.by_name ? 5 : 1;
		view.panel_label(canvas, place, row, names + 3, server.destination(), dim, place.columns - names - 3 - end);
		if (server.by_name) view.panel_label(canvas, place, row, place.columns - 4, "ssh", dim);
	}
}

fn void TerminalApp.draw_form(&self, Framebuffer* target, Canvas* canvas, PanelPlace* place)
{
	ServerPanel* panel = &self.servers;
	View* view = &self.view;
	view.panel_label(canvas, place, 0, 1, panel.is_new ? "New server" : string::tformat(panel.edited.by_name ? "Color of %s" : "Change %s", panel.edited.name), TITLE_TEXT, style: BOLD);
	foreach (field : FormField::values)
	{
		int row = 1 + field.ordinal;
		if (row >= place.rows - 1) break;
		bool active = field == panel.field;
		int y = place.top + row * view.cell_height;
		view.panel_label(canvas, place, row, 1, field.label, active ? 0xFFFFFF : PANEL_HINT);
		int left = place.left + PANEL_LABEL * view.cell_width;
		int width = (place.columns - PANEL_LABEL) * view.cell_width;
		if (active && width > 0) canvas.fill_rect({ left, y, width, view.cell_height }, STATUS_BACKGROUND);
		if (field == COLOR)
		{
			String name = panel.colored ? string::tformat("#%06x", panel.color) : "none";
			foreach (&named : SERVER_COLORS[1..]) if (panel.colored && named.color == panel.color) name = named.name;
			if (panel.colored && width > 0) canvas.fill_rect({ left, y + view.cell_height / 5, 2 * view.cell_width, view.cell_height - 2 * (view.cell_height / 5) }, panel.color);
			view.panel_label(canvas, place, row, PANEL_LABEL + (panel.colored ? 3 : 0), name, active ? 0xFFFFFF : TITLE_TEXT);
			continue;
		}
		if (active)
		{
			self.draw_panel_field(target, place, row, PANEL_LABEL);
			if (panel.shown.active()) continue;
		}
		String text = panel.texts[field.ordinal].str_view();
		if (text.len)
		{
			view.panel_label(canvas, place, row, PANEL_LABEL, text, panel.edited.by_name ? PANEL_HINT : TITLE_TEXT);
			continue;
		}
		if (panel.edited.by_name) continue;
		String what;
		switch (field)
		{
			case NAME:    what = "the address";
			case ADDRESS: what = "example.org or 203.0.113.7";
			case KEY:     what = "ssh decides";
			case PORT:    what = "22";
			default:      what = "the same as here";
		}
		view.panel_label(canvas, place, row, PANEL_LABEL + 1, what, 0x5A6675);
	}
}

<* Where an input method shows its suggestions. *>
fn Rect TerminalApp.panel_caret(&self)
{
	ServerPanel* panel = &self.servers;
	View* view = &self.view;
	PanelPlace place = self.panel_place();
	int column = panel.view == FORM ? PANEL_LABEL : (int)SERVER_LABEL.len;
	int row = panel.view == FORM ? 1 + panel.field.ordinal : 0;
	column += panel.shown.place(0, math::max(place.columns - column, 1)).caret;
	return { place.left + column * view.cell_width, place.top + row * view.cell_height, view.cell_width, view.cell_height };
}

// ---- Pointer ----

<* Returns whether the event was for the panel. A click next to it closes it, and does nothing else. *>
fn bool TerminalApp.panel_pointer(&self, PointerEvent* event)
{
	ServerPanel* panel = &self.servers;
	if (self.pointer_y < self.view.title_height)
	{
		if (event.action == PRESS) self.close_servers();
		return false;
	}
	PanelPlace place = self.panel_place();
	int row = place.row_at(&self.view, self.pointer_y);
	bool inside = contains(place.area, self.pointer_x, self.pointer_y);
	bool on_row = inside && row >= 1 && row < place.rows - 1;
	int index = on_row ? (panel.view == FORM ? row - 1 : panel.first + row - 1) : -1;
	bool exists = index >= 0 && index < (panel.view == FORM ? (int)FormField::len : panel.found_count);
	switch (event.action)
	{
		case ENTER:
		case MOTION:
			self.window.set_cursor(exists ? "pointer" : "default");
			if (!exists || panel.view == FORM || index == panel.selected) return true;
			panel.selected = index;
			panel.removing = -1;
			self.panel_changed();
		case SCROLL:
			if (panel.view == FORM || !event.scroll_steps) return true;
			panel.select(panel.selected + event.scroll_steps);
			self.panel_changed();
		case PRESS:
			if (!inside)
			{
				self.close_servers();
				return true;
			}
			if (!exists || event.button != input::BUTTON_LEFT) return true;
			if (panel.view == SERVERS)
			{
				panel.selected = index;
				self.connect_chosen(IN_TAB);
				return true;
			}
			if (!panel.edited.by_name) panel.field = FormField::from_ordinal(index);
			self.panel_changed();
		default:
			break;
	}
	return true;
}
