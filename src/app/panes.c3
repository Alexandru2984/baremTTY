<* Several programs next to each other in a tab. parts.c3 divides the room between them. *>
module bt::app;
import std::math @norecurse, std::os::env, std::time;
import bt::config, bt::gfx, bt::term, bt::pty, bt::input, bt::platform::wayland;

<* In all tabs together. *>
const int MAX_PANES = 32;
// Two descriptors for each one, and one for each program that was told to end.
$assert 3 * MAX_PANES <= wayland::MAX_WATCHED;

const int MIN_PANE_COLUMNS @private = 10;
const int MIN_PANE_ROWS @private = 2;
<* How far away from a line the pointer still takes hold of it, in logical pixels. *>
const int LINE_REACH @private = 2;
const uint LINE_COLOR @private = TITLE_HOVER;

struct Pane
{
	Tab* tab;
	Part* part;
	<* Set by arrange_panes(). *>
	Place place;

	Terminal terminal;
	Pty pty;
	SearchBar search;
	<* Runs the command of the command line, whose exit status is passed on, and not a shell. *>
	bool command;
	<* To the server on which the shell runs. Null if it runs here. *>
	Connection* connection;
	<* What runs where. For programs that give themselves no title, and only up to date if there are several panes. *>
	char[128] label;
	int label_length;

	// How it was drawn last, to find changes that are not recorded where they happen.
	CursorLook cursor;
	Rect thumb;
	uint background;
	<* Numbers of the frames that have to show a change, like those in Terminal: of everything, and of the scroll bar. *>
	ulong changed;
	ulong bar_changed;
	<* The link under the pointer while Ctrl is held, 0 for none. *>
	uint hovered_link;
	<* What a search has found in the visible rows. *>
	Match[] matches;

	<* Deadlines, 0 if there is none. *>
	Clock show_anyway;
	Clock look;
}

fn void Pane.free(&self)
{
	self.search.free();
	free_connection(self.connection);
	self.pty.close();
	self.terminal.free();
	mem::free(self);
}

<* Whether something would be lost with the pane. A shell that waits for a command is not worth a question, unless it runs elsewhere. *>
fn bool Pane.busy(&self) => self.command || (self.connection && !self.connection.lost) || self.pty.runs_something();

<* Finds out what runs where. Returns whether that is something new. *>
fn bool Pane.find_label(&self) => @pool()
{
	// Its name was chosen by the user.
	if (self.connection) return false;
	String directory = self.pty.directory(tmem);
	String home = env::tget_var("HOME") ?? "";
	if (directory.len > 1)
	{
		if (directory == home)
		{
			directory = "~";
		}
		else if (try slash = directory.rindex_of_char('/'))
		{
			directory = directory[slash + 1..];
		}
	}
	String label = directory;
	if (self.command || !self.pty.in_foreground()) label = string::tformat(directory.len ? "%s · %s" : "%s", self.pty.program(tmem), directory);
	int length = (int)math::min(label.len, (sz)self.label.len);
	while (length < label.len && length > 0 && label[length] & 0xC0 == 0x80) length--;
	label = label[:length];
	if (label == (String)self.label[:self.label_length]) return false;
	self.label[:length] = label[..];
	self.label_length = length;
	return true;
}

// ---- Places ----

fn int View.line_width(&self) => math::max(self.scale.pixels(1), 1);

<* The line at the upper edge of each of several panes, which says where the keys go. *>
fn int View.mark_height(&self) => 2 * self.line_width();

fn PartRules View.part_rules(&self)
{
	int margins = 2 * self.scale.pixels(self.padding);
	return {
		.line = self.line_width(),
		.width = MIN_PANE_COLUMNS * self.cell_width + margins + self.scale.pixels(BAR_WIDTH),
		.height = MIN_PANE_ROWS * self.cell_height + margins + self.mark_height(),
	};
}

<* Whether a pane can be seen now. *>
fn bool TerminalApp.shows(&self, Pane* pane) => pane.tab == self.tab && (!self.tab.zoomed || pane == self.tab.pane);

fn Pane*[] TerminalApp.shown_panes(&self, Pane*[MAX_PANES]* buffer)
{
	int count;
	foreach (pane : self.panes[:self.pane_count]) if (self.shows(pane)) (*buffer)[count++] = pane;
	return (*buffer)[:count];
}

fn bool Pane.colored(&self) => self.connection && self.connection.colored;

<* The height of the line in the color of the server. There may be none. *>
fn int View.server_line(&self, Connection* connection) => connection && connection.colored ? self.scale.pixels(SERVER_LINE) : 0;

<* With the mark at the upper edge. *>
fn Rect TerminalApp.area_of(&self, Pane* pane)
{
	bool alone = pane.tab.root.pane || pane.tab.zoomed;
	return alone ? self.view.whole.area : pane.part.area;
}

<* The height of what is above the text. A pane alone in its tab needs no mark, unless its server has a color. *>
fn int TerminalApp.mark_of(&self, Pane* pane)
{
	int mark = pane.tab.root.pane ? 0 : self.view.mark_height();
	return mark + self.view.server_line(pane.connection);
}

fn Place TerminalApp.place_of(&self, Pane* pane)
{
	return self.view.place_below(self.area_of(pane), self.mark_of(pane));
}

fn Place View.place_below(&self, Rect area, int mark)
{
	mark = math::min(mark, area.height);
	area.y += mark;
	area.height -= mark;
	return self.place_in(area);
}

<* Finds the places of all panes that are shown. *>
fn void TerminalApp.arrange_panes(&self)
{
	PartRules rules = self.view.part_rules();
	self.tab.root.arrange(self.view.whole.area, &rules);
	Pane*[MAX_PANES] buffer;
	foreach (pane : self.shown_panes(&buffer))
	{
		Place place = self.place_of(pane);
		if (place == pane.place) continue;
		pane.place = place;
		self.layout_changed = self.frame();
	}
}

<* Draws the lines between the panes, and the marks at their upper edges. *>
fn void TerminalApp.draw_lines(&self, Canvas* canvas)
{
	Tab* tab = self.tab;
	if (!tab.zoomed) draw_dividers(tab.root, canvas);
	Pane*[MAX_PANES] buffer;
	foreach (pane : self.shown_panes(&buffer)) self.draw_mark(canvas, pane);
}

<* Which pane receives input, and the color of the server it is connected to. *>
fn void TerminalApp.draw_mark(&self, Canvas* canvas, Pane* pane)
{
	Rect area = self.area_of(pane);
	int height = math::min(self.mark_of(pane), area.height);
	bool shares = !pane.tab.root.pane;
	int thin = shares ? math::min(self.view.mark_height(), height) : 0;
	bool active = pane == self.tab.pane && self.focused;
	if (pane.colored()) canvas.fill_rect({ area.x, area.y, area.width, height }, pane.connection.color);
	// A server may have any color, so the mark of the pane goes along the line and does not replace it.
	uint color = active ? TAB_ACCENT : LINE_COLOR;
	if (shares && (active || !pane.colored())) canvas.fill_rect({ area.x, area.y, area.width, thin }, color);
}

fn void draw_dividers(Part* part, Canvas* canvas) @private
{
	if (part.pane) return;
	canvas.fill_rect(part.line(), LINE_COLOR);
	foreach (half : part.halves) draw_dividers(half, canvas);
}

// ---- Opening and closing ----

<* Starts a program. An empty command is the shell. *>
fn void? TerminalApp.start_pane(&self, Pane* pane, String[] command, String directory, int columns, int rows, Problems* problems = null)
{
	start_terminal(&pane.terminal, self.config, columns, rows);
	if (problems) print_problems(&pane.terminal, problems);
	pane.pty = pty::spawn(command, columns, rows, self.config.term, VERSION, directory)!;
	self.panes[self.pane_count++] = pane;
}

fn void TerminalApp.watch(&self, Pane* pane)
{
	self.window.watch(pane.pty.master);
	self.window.watch(pane.pty.process);
}

fn bool TerminalApp.has_room(&self) => @pool()
{
	if (self.pane_count < MAX_PANES) return true;
	self.show_notice(string::tformat("More than %d tabs and panes are not possible.", MAX_PANES));
	return false;
}

<*
 Divides the pane that receives input. The new one is below it or at its right side.
 @param connection : "As for open_tab()"
*>
fn void TerminalApp.open_pane(&self, bool below, Connection* connection = null) => @pool()
{
	if (!self.has_room())
	{
		free_connection(connection);
		return;
	}
	self.zoom(false);
	Tab* tab = self.tab;
	Pane* last = tab.pane;
	PartRules rules = self.view.part_rules();
	Rect area = last.part.area;
	if (below ? area.height < 2 * rules.height + rules.line : area.width < 2 * rules.width + rules.line)
	{
		self.show_notice("There is no room for another pane.");
		free_connection(connection);
		return;
	}
	ulong frame = self.frame();
	Pane* pane = mem::new(Pane, { .tab = tab, .connection = connection });
	last.part.divide(pane, below);
	tab.root.arrange(self.view.whole.area, &rules);
	Place place = self.place_of(pane);
	String[] command = connection ? connection.command : shell_command(self.config);
	String directory = connection ? connection.directory : last.directory(tmem);
	if (catch self.start_pane(pane, command, directory, place.columns, place.rows))
	{
		self.show_notice(connection ? "ssh cannot be started." : "The shell cannot be started.");
		pane.part.remove();
		pane.free();
		return;
	}
	self.watch(pane);
	foreach (each : self.panes[:self.pane_count]) each.find_label();
	self.focus_pane(pane);
	self.show_panes(frame);
}

<* Ends a program and forgets its pane, which has no part any more. *>
fn void TerminalApp.end_pane(&self, Pane* pane)
{
	foreach (int i, each : self.panes[:self.pane_count])
	{
		if (each != pane) continue;
		self.pane_count--;
		for (int next = i; next < self.pane_count; next++) self.panes[next] = self.panes[next + 1];
		break;
	}
	if (self.pointed == pane) self.pointed = null;
	if (self.clicked_pane == pane) self.clicked_pane = null;
	self.window.unwatch(pane.pty.master);
	pane.pty.hang_up();
	if (!pane.pty.ended() && self.leaving_count < MAX_PANES)
	{
		// Its end is still to come, see descriptor_ready().
		self.leaving[self.leaving_count++] = pane.pty;
		pane.pty = {};
	}
	else
	{
		self.window.unwatch(pane.pty.process);
	}
	pane.free();
}

<* Closes the tab with its last pane. *>
fn void TerminalApp.close_pane(&self, Pane* pane)
{
	Tab* tab = pane.tab;
	if (tab.root.pane)
	{
		self.close_tab(tab);
		return;
	}
	if (self.closing_pane == pane) self.hide_notice();
	ulong frame = self.frame();
	Pane* next = pane.part.remove();
	if (tab.pane == pane || tab.root.pane) tab.zoomed = false;
	if (tab.pane == pane)
	{
		if (tab == self.tab)
		{
			self.leave_pane();
			tab.pane = next;
			next.terminal.continue_from(frame);
			self.enter_pane();
		}
		else
		{
			tab.pane = next;
		}
	}
	// A line may be held that does not exist any more.
	if (tab == self.tab && (self.drag == LINE || self.pointed == pane)) self.drag = NOTHING;
	self.end_pane(pane);
	// Its history was a large part of all memory in use, and lies between other things.
	malloc_trim(0);
	if (tab == self.tab) self.show_panes(frame);
	self.titles_changed();
}

<* Closes a pane of which the user knows what is lost: if a program runs, the first time only says so. *>
fn void TerminalApp.ask_to_close_pane(&self, Pane* pane) => @pool()
{
	if (pane.tab.root.pane)
	{
		self.ask_to_close(pane.tab);
		return;
	}
	if (self.closing_pane != pane && pane.busy())
	{
		String program = pane.pty.program(tmem);
		self.show_notice(string::tformat("%s is still running. Close the pane again to end it.", program.len ? program : "A program"));
		self.closing_pane = pane;
		return;
	}
	self.close_pane(pane);
}

// ---- Which one receives input ----

<* As if the button of the mouse was released, but without the effect of a click. *>
fn void TerminalApp.end_drag(&self)
{
	if (self.drag == REPORTED && self.pointed) self.report_mouse(self.pointed, RELEASE, mouse_button(self.drag_button), self.reported);
	self.show_link(0);
	self.drag = NOTHING;
	self.autoscroll = (Clock)0;
	self.pressed_link = 0;
}

<* Nothing that was begun in one pane goes on in another. *>
fn void TerminalApp.leave_pane(&self)
{
	self.end_drag();
	if (self.focused && self.tab.pane.terminal.modes.focus_events) self.send("\e[O");
	self.preedit = {};
	self.input = {};
	self.answered_input = {};
	self.hide_notice();
}

fn void TerminalApp.enter_pane(&self)
{
	if (self.focused && self.tab.pane.terminal.modes.focus_events) self.send("\e[I");
	self.announce_title();
	self.restart_blinking();
	self.update_timer();
	self.window.request_redraw();
}

<* Another pane of the same tab receives input. *>
fn void TerminalApp.focus_pane(&self, Pane* pane)
{
	if (pane == self.tab.pane) return;
	self.zoom(false);
	self.leave_pane();
	self.tab.pane = pane;
	self.marks_changed = self.frame();
	self.titles_changed();
	self.enter_pane();
}

<* Has to follow if other panes are shown than before. `frame` is the number of the next one. *>
fn void TerminalApp.show_panes(&self, ulong frame)
{
	foreach (pane : self.panes[:self.pane_count])
	{
		bool shown = self.shows(pane);
		pane.show_anyway = shown && pane.terminal.modes.synchronized ? after(SYNCHRONIZED_LIMIT) : (Clock)0;
		if (shown) pane.terminal.continue_from(frame);
	}
	self.layout_changed = frame;
	self.view.strips.stale = true;
	self.arrange_panes();
	self.point_to(self.pane_at_pointer());
	self.titles_changed();
	self.update_timer();
	self.window.request_redraw();
}

<* Shows only the pane that receives input, or all of them again. *>
fn void TerminalApp.zoom(&self, bool zoomed)
{
	Tab* tab = self.tab;
	if (tab.zoomed == zoomed || tab.root.pane) return;
	ulong frame = self.frame();
	tab.zoomed = zoomed;
	self.show_panes(frame);
	self.announce_title();
}

<* Moves the line that is next to the pane that receives input. *>
fn void TerminalApp.move_line(&self, Direction direction)
{
	View* view = &self.view;
	Part* part = self.tab.pane.part.line_around(direction.vertical());
	if (!part || self.tab.zoomed) return;
	Rect line = part.line();
	int step = part.stacked ? view.cell_height : 2 * view.cell_width;
	int position = (part.stacked ? line.y : line.x) + (direction.forward() ? step : -step);
	PartRules rules = view.part_rules();
	part.move_line(position, &rules);
	self.window.request_redraw();
}

<* Handles the keys for panes. Most of them are left to the program while there is only one. *>
fn bool TerminalApp.pane_shortcut(&self, KeyEvent* event)
{
	Modifiers held = event.modifiers;
	if (!held.shift || held.logo || held.ctrl == held.alt) return false;
	Direction direction;
	switch (event.keysym)
	{
		case 'o':
		case 'O':
		case 'e':
		case 'E':
			if (!held.ctrl) return false;
			if (!event.repeated) self.open_pane(event.keysym == 'e' || event.keysym == 'E');
			return true;
		case input::KEY_RETURN:
		case input::KEY_KP_ENTER:
			if (!held.ctrl || self.tab.root.pane) return false;
			if (!event.repeated) self.zoom(!self.tab.zoomed);
			return true;
		case input::KEY_LEFT:  direction = LEFT;
		case input::KEY_RIGHT: direction = RIGHT;
		case input::KEY_UP:    direction = UP;
		case input::KEY_DOWN:  direction = DOWN;
		default:               return false;
	}
	if (self.tab.root.pane) return false;
	if (held.alt)
	{
		self.move_line(direction);
		return true;
	}
	Pane* next = self.tab.pane.part.neighbor(direction);
	if (next) self.focus_pane(next);
	return true;
}

// ---- Pointer ----

<* The pane below the pointer, or the nearest one. *>
fn Pane* TerminalApp.pane_at_pointer(&self) => self.tab.zoomed ? self.tab.pane : self.tab.root.pane_at(self.pointer_x, self.pointer_y);

<* The divided part whose line is below the pointer, or null. *>
fn Part* TerminalApp.line_at_pointer(&self)
{
	if (self.tab.zoomed || self.pointer_y < self.view.title_height) return null;
	return self.tab.root.line_at(self.pointer_x, self.pointer_y, self.view.scale.pixels(LINE_REACH));
}

fn void TerminalApp.point_to(&self, Pane* pane)
{
	if (pane == self.pointed) return;
	if (self.pointed)
	{
		self.show_link(0);
		self.hover(self.title_bar.hovered, false);
	}
	self.over_bar = false;
	self.scroll_rest = 0;
	self.reported = { -1, -1 };
	self.pointed = pane;
}

fn void TerminalApp.drag_line(&self)
{
	PartRules rules = self.view.part_rules();
	self.held_line.move_line((self.held_line.stacked ? self.pointer_y : self.pointer_x) - self.line_grip, &rules);
	self.window.request_redraw();
}
