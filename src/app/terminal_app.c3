<*
 The terminal window: connects the window with the programs that are shown and the state of their terminals.
 tabs.c3 and panes.c3 handle several of them.
*>
module bt::app;
import libc, std::io, std::core::log, std::math @norecurse, std::time;
import bt::config, bt::gfx, bt::text, bt::term, bt::pty, bt::input, bt::platform, bt::platform::wayland, bt::diag, bt::crash;

const int LINES_PER_WHEEL_STEP @private = 3;

<* Output is processed for at most this long before other events get their turn. *>
const long READ_SLICE @private = 4_000_000;
<* The same for programs that do not receive the input. *>
const long OTHER_READ_SLICE @private = 1_000_000;
<* In the meantime the compositor is asked this often whether it wants something, like the next frame. *>
const long EVENT_INTERVAL @private = 100_000;
<* A program that announces a frame has to finish it within this time, in milliseconds. *>
const long SYNCHRONIZED_LIMIT @private = 150;
const long AUTOSCROLL_INTERVAL @private = 40;
const long BLINK_INTERVAL @private = 530;
<* Without anything new the cursor stops blinking after about ten seconds, so the CPU can sleep. *>
const int MAX_BLINKS @private = 20;

<* In nanoseconds. *>
const long DOUBLE_CLICK_TIME @private = 400_000_000;
<* A click that only activates the window does not move the cursor of the shell. *>
const long FOCUS_CLICK_TIME @private = 200_000_000;

<* Heap that images and lines have left is given back to the system from this size on. *>
const sz BYTES_WORTH_RETURNING @private = 16 * 1024 * 1024;
<* So long after a crash new windows say where its report is. *>
const long SECONDS_TO_TELL_CRASH @private = 600;
const uint BAR_COLOR @private = 0x3B4656;
const uint BAR_COLOR_ACTIVE @private = 0x6B7C94;

enum Drag @private
{
	NOTHING,
	SELECTION,
	SCROLL_BAR,
	TAB,
	<* The line between two panes. *>
	LINE,
	<* The button was pressed for the program. *>
	REPORTED,
}

struct TerminalApp (WindowHandler)
{
	Config* config;
	<* Options of the command line, see open_window(). *>
	String[] arguments;
	Window* window;
	View view;
	Tab*[MAX_TABS] tabs;
	int tab_count;
	<* The one that is shown. Its pane receives input. *>
	Tab* tab;
	<* Those of all tabs. *>
	Pane*[MAX_PANES] panes;
	int pane_count;
	<* The one below the pointer, or where a button is held. *>
	Pane* pointed;
	<* Programs that have not ended yet although their pane was closed. *>
	Pty[MAX_PANES] leaving;
	int leaving_count;
	<* Of the command from the command line. *>
	int exit_status;
	TitleBar title_bar;
	ServerPanel servers;

	char[128] notice;
	int notice_length;
	<* What the user was asked about and may close now. *>
	Tab* closing;
	Pane* closing_pane;
	bool closing_window;

	bool focused;
	Clock focused_since;

	<* Bytes of images, their scaled rows and all histories, the most since memory was given back. *>
	sz most_bytes;

	<* Numbers of the frames that have to show a change, like those in Terminal. *>
	ulong layout_changed;
	ulong title_changed;
	<* Of the marks that say which pane receives input. *>
	ulong marks_changed;
	<* The frame shown last, 0 if there was none. *>
	ulong shown;
	InputText preedit;

	<* In physical pixels. *>
	double pointer_x;
	double pointer_y;
	Drag drag;
	uint drag_button;
	<* Cell under the pointer in the latest report to the program. *>
	Position reported;
	double thumb_grip;
	<* What is dragged, and where it was taken hold of. *>
	Part* held_line;
	double line_grip;
	bool over_bar;
	<* Consecutive clicks on the same cell. *>
	int clicks;
	Clock clicked;
	Position clicked_cell;
	Pane* clicked_pane;
	<* A button of the title bar, or the cross of a tab. *>
	TitlePlace pressed_place;
	double scroll_rest;
	uint pressed_link;
	<* The key whose press was meant for the terminal itself, so its release is too. *>
	uint own_key;

	<* Deadlines, 0 if there is none. *>
	Clock autoscroll;
	Clock blink;
	<* The cursor is in the invisible phase. *>
	bool blinked_off;
	int blinks;

	<* The oldest input that no output has followed yet, and the oldest one with output that is not shown yet. *>
	InputTimes input;
	InputTimes answered_input;

	long bytes_read;
	fault failure;
}

<* Returns the exit status. *>
fn int? run_terminal(Options* options, KernelSet kernels, Problems* problems)
{
	Config* config = &options.config;
	TerminalApp app = { .config = config, .arguments = options.arguments, .view.kernels = kernels, .layout_changed = 1, .title_changed = 1 };
	View* view = &app.view;
	defer app.free();
	view.load_fonts(options.font_path, config, problems)!;
	app.tab = app.add_tab(options.command.len ? options.command : shell_command(config), "", config.columns, config.rows, problems)!;
	app.tab.pane.command = options.command.len != 0;
	app.pointed = app.tab.pane;
	view.show_tabs(1);

	app.window = wayland::open({
		.title = "baremTTY",
		.app_id = "baremtty",
		.undecorated = options.title_bar,
		.frame_limit = config.frame_limit,
		.input_method = config.input_method,
		.log_frames = config.frame_log.len != 0,
	}, &app)!;
	app.watch(app.tab.pane);
	app.tell_crash();
	defer if (config.diagnostics) app.report(kernels);
	defer if (config.frame_log.len) app.write_frames(config.frame_log);
	app.window.run()!;
	if (app.failure) return app.failure~;
	// Like other tools that run a command. The status of a shell is just that of its last one.
	return app.exit_status;
}

<* Whoever has started the last window from a menu has only seen it vanish. *>
fn void TerminalApp.tell_crash(&self)
{
	String report = crash::recent_report(SECONDS_TO_TELL_CRASH);
	if (!report.len) return;
	ZString home = libc::getenv("HOME");
	String prefix = home && home.char_len() ? string::tformat("%s/", home) : "";
	if (prefix.len && report.starts_with(prefix)) report = string::tformat("~/%s", report[prefix.len..]);
	self.show_notice(string::tformat("A window has crashed: %s", report));
}

<* Empty for the shell of the user without any arguments. *>
fn String[] shell_command(Config* config) @private
{
	if (!config.shell.len && !config.shell_arguments.len) return {};
	String[] command = mem::temp_array(String, config.shell_arguments.len + 1);
	command[0] = config.shell.len ? config.shell : pty::default_shell().str_view();
	command[1..] = config.shell_arguments[..];
	return command;
}

fn void start_terminal(Terminal* terminal, Config* config, int columns, int rows) @private
{
	terminal.init(columns, rows, config.scrollback);
	terminal.version = VERSION;
	terminal.ambiguous_width = config.wide_ambiguous ? 2 : 1;
	terminal.allow_clipboard = config.clipboard_write;
	terminal.read_image_file = &read_image_file;
	terminal.allow_image_files = config.image_files;

	Defaults defaults = { .palette = term::initial_palette(), .cursor_shape = config.cursor_shape, .cursor_blink = config.cursor_blink };
	defaults.palette.foreground = config.foreground;
	defaults.palette.background = config.background;
	defaults.palette.cursor = config.cursor_color;
	defaults.palette.colors[:16] = config.palette[..];
	terminal.use_defaults(defaults);
}

<* Shows mistakes in the settings. Started from a menu, nobody would see them on the standard error output. *>
fn void print_problems(Terminal* terminal, Problems* problems) @private
{
	String[] lines = problems.text.str_view().trim().tsplit("\n");
	foreach (line : problems.count ? lines : {})
	{
		terminal.feed("\e[33mbaremtty: ");
		foreach (i, &c : line) if (*c < ' ' || *c == 0x7F) *c = '?';
		terminal.feed(line);
		terminal.feed("\e[m\r\n");
	}
}

fn void TerminalApp.free(&self)
{
	if (self.window) self.window.close();
	foreach (pane : self.panes[:self.pane_count]) pane.free();
	foreach (tab : self.tabs[:self.tab_count])
	{
		tab.root.free();
		mem::free(tab);
	}
	foreach (&pty : self.leaving[:self.leaving_count]) pty.close();
	self.servers.free();
	self.view.free();
}

<* The number of the next frame. All panes that are shown count together. *>
fn ulong TerminalApp.frame(&self) => self.tab.pane.terminal.frame;

fn void TerminalApp.write_frames(&self, String path)
{
	if (catch err = self.window.frames.write(path)) log::error("cannot write the times of the frames to %s: %s", path, err);
}

fn void TerminalApp.preferred_size(&self, Scale scale, bool decorated, int* width, int* height) @dynamic
{
	// Several panes share the cells of the window.
	Place* whole = &self.view.whole;
	bool single = self.tab.root.pane && !self.tab.pane.colored();
	int columns = single ? self.tab.pane.terminal.columns : whole.columns;
	int rows = single ? self.tab.pane.terminal.rows : whole.rows;
	if (catch err = self.view.size_for(scale, decorated, columns, rows, width, height))
	{
		log::warn("cannot scale the font: %s", err);
	}
}

fn void TerminalApp.report(&self, KernelSet kernels)
{
	report_window(self.window, kernels);
	io::eprintfn("tabs=%d", self.tab_count);
	io::eprintfn("panes=%d", self.pane_count);
	io::eprintfn("columns=%d", self.tab.pane.terminal.columns);
	io::eprintfn("rows=%d", self.tab.pane.terminal.rows);
	io::eprintfn("history=%d", self.tab.pane.terminal.grid.history);
	io::eprintfn("bytes_read=%d", self.bytes_read);
	io::eprintfn("image_bytes=%d", self.tab.pane.terminal.images.bytes);
	io::eprintfn("scaled_image_bytes=%d", self.view.strips.bytes);
	GlyphCache* glyphs = &self.view.font.cache;
	io::eprintfn("glyph_cache_hits=%d", glyphs.hits);
	io::eprintfn("glyph_cache_misses=%d", glyphs.misses);
	io::eprintfn("glyph_cache_evictions=%d", glyphs.evictions);
	io::eprintfn("glyph_cache_bytes=%d", glyphs.bytes);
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
	Pane*[MAX_PANES] buffer;
	Pane*[] panes = self.shown_panes(&buffer);
	foreach (pane : panes) self.find_changes(pane);
	self.return_memory(panes);

	View* view = &self.view;
	Canvas canvas = { target, view.kernels };
	ulong base = info.contents;
	bool everything = !base || self.layout_changed > base;
	Damage* damage = &info.damage;
	if (view.title_height && (everything || self.title_changed > base)) self.draw_title_bar(target);
	if (view.title_height && self.title_changed > self.shown) damage.add({ 0, 0, view.width, view.title_height });
	foreach (pane : panes) self.draw_pane(target, pane, info, everything);
	if (everything || self.marks_changed > base) self.draw_lines(&canvas);
	if (self.marks_changed > self.shown && !self.tab.root.pane)
	{
		foreach (pane : panes)
		{
			int height = self.mark_of(pane);
			damage.add({ pane.place.area.x, pane.place.area.y - height, pane.place.area.width, height });
		}
	}
	if (self.servers.active()) self.draw_panel(target);
	if (self.notice_length) view.draw_status(target, &view.whole, (String)self.notice[:self.notice_length]);

	if (self.layout_changed > self.shown)
	{
		*damage = {};
		damage.add({ 0, 0, view.width, view.height });
	}
	// Not visible outside of the window, which an empty list would not say.
	if (!damage.count) damage.add({ 0, 0, 1, 1 });
	self.tell_cursor();
	foreach (pane : panes) self.shown = pane.terminal.drawn();
	info.input = self.answered_input;
	self.answered_input = {};
	info.contents = self.shown;
}

fn void TerminalApp.draw_title_bar(&self, Framebuffer* target) => @pool()
{
	TabLook[MAX_TABS] looks;
	foreach (i, tab : self.tabs[:self.tab_count])
	{
		looks[i] = { .title = self.title_of(tab), .mark = tab.mark, .shown = tab == self.tab };
		if (!tab.pane.colored()) continue;
		looks[i].color = tab.pane.connection.color;
		looks[i].colored = true;
	}
	self.title_bar.draw(&self.view, target, looks[:self.tab_count], self.tab.pane.background);
}

<* Draws what the buffer lacks of a pane. *>
fn void TerminalApp.draw_pane(&self, Framebuffer* target, Pane* pane, FrameInfo* info, bool everything)
{
	View* view = &self.view;
	Place* place = &pane.place;
	Terminal* terminal = &pane.terminal;
	Canvas canvas = { target, view.kernels };
	ulong base = info.contents;
	Damage* damage = &info.damage;
	everything |= pane.changed > base;
	if (everything) canvas.fill_rect(place.area, pane.background);
	if (pane.changed > self.shown) damage.add(place.area);

	view.hovered_link = pane.hovered_link;
	view.matches = pane.matches;
	int first_damaged = -1;
	for (int row = 0; row <= place.rows; row++)
	{
		if (row < place.rows && (everything || pane.row_changed(row, base))) self.draw_row(target, pane, row);
		bool damaged = row < place.rows && pane.row_changed(row, self.shown);
		if (damaged && first_damaged < 0) first_damaged = row;
		if (!damaged && first_damaged >= 0)
		{
			damage.add(view.row_area(place, first_damaged, row - first_damaged));
			first_damaged = -1;
		}
	}
	if (everything || pane.bar_changed > base) self.draw_bar(&canvas, pane);
	if (pane.bar_changed > self.shown) damage.add(view.bar_track(place));
	// Any change of the link redraws all rows.
	if (pane.hovered_link) view.draw_status(target, place, terminal.link_uri(pane.hovered_link));
	if (pane.search.active) view.draw_search(target, pane);
}

<* Frees the scaled rows of images that are gone, and gives memory back if much less is in use than before. *>
fn void TerminalApp.return_memory(&self, Pane*[] shown)
{
	self.view.strips.clean(shown);
	sz bytes = self.view.strips.bytes;
	foreach (pane : self.panes[:self.pane_count]) bytes += pane.terminal.images.bytes + pane.terminal.primary.store.bytes;
	self.most_bytes = math::max(self.most_bytes, bytes);
	if (self.most_bytes - bytes < BYTES_WORTH_RETURNING) return;
	self.most_bytes = bytes;
	malloc_trim(0);
}

fn void TerminalApp.draw_row(&self, Framebuffer* target, Pane* pane, int row)
{
	Terminal* terminal = &pane.terminal;
	self.view.draw_row(target, &pane.place, terminal, row, &pane.cursor);
	bool has_preedit = pane == self.tab.pane && self.preedit.active() && !terminal.view && row == terminal.cursor.y;
	if (has_preedit) self.view.draw_preedit(target, &pane.place, terminal, &self.preedit);
}

<* Input methods show their suggestions next to the cursor. *>
fn void TerminalApp.tell_cursor(&self)
{
	View* view = &self.view;
	Pane* pane = self.tab.pane;
	Cursor* cursor = &pane.terminal.cursor;
	int column = cursor.x;
	if (self.preedit.active()) column = self.preedit.place(cursor.x, pane.place.columns).caret;
	if (pane.search.active) column = pane.search_caret();
	Rect row = view.row_area(&pane.place, pane.search.active ? pane.search_row() : cursor.y);
	Rect place = { row.x + column * view.cell_width, row.y, view.cell_width, view.cell_height };
	if (self.servers.active()) place = self.panel_caret();
	double factor = view.scale.factor();
	self.window.set_text_cursor({
		(int)((double)place.x / factor),
		(int)((double)place.y / factor),
		math::max((int)((double)view.cell_width / factor), 1),
		math::max((int)((double)view.cell_height / factor), 1),
	});
}

<* Whether a visible row differs from how it was in an earlier frame. *>
fn bool Pane.row_changed(&self, int row, ulong frame)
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
		self.title_changed = self.frame();
	}
	if (self.view.layout(info)!) self.layout_changed = self.frame();
	self.arrange_panes();
	// Those that were hidden while the size changed learn about it now, so that their lines are not wrapped again and again.
	Pane*[MAX_PANES] buffer;
	foreach (pane : self.shown_panes(&buffer)) self.fit(pane);
}

<* Tells a program the size of its pane. *>
fn void TerminalApp.fit(&self, Pane* pane)
{
	View* view = &self.view;
	Terminal* terminal = &pane.terminal;
	int columns = pane.place.columns;
	int rows = pane.place.rows;
	bool same_cells = view.cell_width == terminal.cell_width && view.cell_height == terminal.cell_height;
	bool same_size = columns == terminal.columns && rows == terminal.rows;
	if (same_cells && same_size) return;
	terminal.set_cell_size(view.cell_width, view.cell_height);
	if (!same_size)
	{
		terminal.resize(columns, rows);
		self.search_resized(pane);
		if (pane == self.pointed && self.drag != LINE) self.drag = NOTHING;
	}
	pane.pty.resize(columns, rows, columns * view.cell_width, rows * view.cell_height);
}

<* Finds out about changes that are not recorded where they happen. *>
fn void TerminalApp.find_changes(&self, Pane* pane)
{
	Terminal* terminal = &pane.terminal;
	SearchBar* search = &pane.search;
	bool receives = pane == self.tab.pane;
	pane.matches = {};
	if (search.active)
	{
		// Any output can add or remove some.
		search.visible_count = terminal.visible_matches(&search.needle, search.visible);
		pane.matches = search.visible[:search.visible_count];
		terminal.touch_all();
	}
	bool covered = receives && (self.blinked_off || self.preedit.active());
	CursorLook cursor = {
		.visible = !terminal.modes.hide_cursor && !covered && terminal.cursor.y + terminal.view < terminal.rows,
		.focused = self.focused && receives,
		.x = terminal.cursor.x,
		.y = terminal.cursor.y,
		.shape = terminal.cursor_shape,
		.color = terminal.palette.cursor,
	};
	if (cursor.x > 0 && terminal.grid.line(cursor.y).at(cursor.x).flags & term::WIDE_TAIL) cursor.x--;
	if (cursor != pane.cursor)
	{
		terminal.refresh_row(pane.cursor.y);
		terminal.refresh_row(cursor.y);
		pane.cursor = cursor;
	}
	Rect thumb = self.view.bar_thumb(&pane.place, terminal);
	if (thumb.y != pane.thumb.y || thumb.height != pane.thumb.height) pane.bar_changed = terminal.frame;
	// A new layout redraws everything, and then the bar may only have moved sideways.
	pane.thumb = thumb;
	uint background = terminal.modes.reverse_screen ? terminal.palette.foreground : terminal.palette.background;
	if (background != pane.background)
	{
		// Also the color of the margins, and of the tab.
		pane.background = background;
		pane.changed = terminal.frame;
		if (receives) self.title_changed = terminal.frame;
	}
}

fn void TerminalApp.draw_bar(&self, Canvas* canvas, Pane* pane)
{
	canvas.fill_rect(self.view.bar_track(&pane.place), pane.background);
	bool active = pane == self.pointed && (self.over_bar || self.drag == SCROLL_BAR);
	if (pane.thumb.height) canvas.fill_rect(pane.thumb, active ? BAR_COLOR_ACTIVE : BAR_COLOR);
}

// ---- The program ----

fn void TerminalApp.descriptor_ready(&self, CInt descriptor) @dynamic
{
	foreach (pane : self.panes[:self.pane_count])
	{
		if (descriptor != pane.pty.master && descriptor != pane.pty.process) continue;
		self.read_output(pane);
		// Everything the program has written before its end was read above.
		if (descriptor != pane.pty.process || !pane.pty.ended()) return;
		if (pane.command) self.exit_status = pane.pty.exit_status;
		if (pane.is_lost())
		{
			self.lose_connection(pane);
		}
		else
		{
			self.close_pane(pane);
		}
		return;
	}
	self.forget_program(descriptor);
}

fn void TerminalApp.read_output(&self, Pane* pane)
{
	Terminal* terminal = &pane.terminal;
	bool receives = pane == self.tab.pane;
	long slice = receives ? READ_SLICE : OTHER_READ_SLICE;
	// As much as the kernel queues, so that the program can go on writing during feed().
	char[65536] buffer @noinit;
	Clock start = clock::now();
	long next_look = EVENT_INTERVAL;
	bool changed;
	while (true)
	{
		char[] data = pane.pty.read(&buffer);
		if (!data.len) break;
		terminal.feed(data);
		self.bytes_read += data.len;
		changed = true;
		long passed = (long)start.to_now();
		if (passed < next_look) continue;
		if (passed >= slice || self.window.has_events()) break;
		next_look = passed + EVENT_INTERVAL;
	}

	if (terminal.reply.len())
	{
		pane.pty.write(terminal.reply.str_view(), pty::MAX_QUEUED_ANSWERS);
		terminal.reply.clear();
	}
	else
	{
		pane.pty.flush();
	}
	if (pane.pty.hung_up)
	{
		self.window.unwatch(pane.pty.master);
	}
	else
	{
		self.window.watch(pane.pty.master, pane.pty.wants_to_write());
	}
	if (!changed) return;
	if (terminal.title_changed)
	{
		terminal.title_changed = false;
		if (receives) self.announce_title();
		if (pane == pane.tab.pane) self.titles_changed();
	}
	// The label of a single pane is not shown.
	if (!terminal.title_length && self.pane_count > 1 && pane.look == (Clock)0) pane.look = after(LABEL_DELAY);
	self.hand_over_clipboard(terminal);
	bool bell = terminal.bell;
	terminal.bell = false;
	if (pane.tab != self.tab)
	{
		self.mark_output(pane.tab);
		if (bell && pane.tab.mark != BELL)
		{
			pane.tab.mark = BELL;
			self.titles_changed();
		}
	}
	if (receives)
	{
		if (self.input.received)
		{
			self.input.answered = (long)start;
			self.input.interpreted = (long)clock::now();
			if (!self.answered_input.received) self.answered_input = self.input;
			self.input = {};
		}
		self.restart_blinking();
	}
	if (self.shows(pane))
	{
		if (terminal.modes.synchronized)
		{
			if (pane.show_anyway == (Clock)0) pane.show_anyway = after(SYNCHRONIZED_LIMIT);
		}
		else
		{
			bool finished = pane.show_anyway != (Clock)0;
			pane.show_anyway = (Clock)0;
			if (receives || finished || !self.waits_for_frame()) self.window.request_redraw();
		}
	}
	self.update_timer();
}

<*
 Whether a pane is in the middle of a frame that would be shown in parts. Then what is new in another one waits
 for its end, unless it could be the answer to a key or completes a frame itself.
*>
fn bool TerminalApp.waits_for_frame(&self)
{
	foreach (pane : self.panes[:self.pane_count]) if (pane.show_anyway != (Clock)0) return true;
	return false;
}

<* Text that the program has sent for the clipboard, see Terminal.allow_clipboard. *>
fn void TerminalApp.hand_over_clipboard(&self, Terminal* terminal)
{
	if (!terminal.wants_clipboard && !terminal.wants_primary) return;
	log::debug("the program has set the clipboard (%d bytes)", terminal.clipboard.len());
	if (terminal.wants_clipboard) self.window.copy_text(terminal.clipboard.str_view());
	if (terminal.wants_primary) self.window.offer_primary(terminal.clipboard.str_view());
	terminal.wants_clipboard = false;
	terminal.wants_primary = false;
	terminal.clipboard.clear();
}

fn void TerminalApp.send(&self, String data) => self.send_to(self.tab.pane, data);

fn void TerminalApp.send_to(&self, Pane* pane, String data)
{
	if (!pane.pty.open()) return;
	if (!pane.pty.write(data)) log::warn("the program does not read its input, %d bytes were dropped", data.len);
	if (!pane.pty.hung_up) self.window.watch(pane.pty.master, pane.pty.wants_to_write());
}

<* The earlier one of two deadlines, of which 0 is none. *>
fn Clock sooner(Clock a, Clock b) @private => a == (Clock)0 || (b != (Clock)0 && b < a) ? b : a;

<* There is a single timer for all deadlines. *>
fn void TerminalApp.update_timer(&self)
{
	Clock next = sooner(self.autoscroll, self.blink);
	foreach (tab : self.tabs[:self.tab_count]) next = sooner(next, tab.quiet);
	foreach (pane : self.panes[:self.pane_count]) next = sooner(next, sooner(pane.show_anyway, pane.look));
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
	foreach (pane : self.panes[:self.pane_count])
	{
		if (pane.show_anyway == (Clock)0 || now < pane.show_anyway) continue;
		pane.terminal.modes.synchronized = false;
		pane.show_anyway = (Clock)0;
		self.window.request_redraw();
	}
	if (self.autoscroll != (Clock)0 && now >= self.autoscroll)
	{
		self.autoscroll = (Clock)0;
		if (self.drag == SELECTION) self.drag_selection();
	}
	if (self.blink != (Clock)0 && now >= self.blink)
	{
		self.blinked_off = !self.blinked_off;
		self.blink = ++self.blinks < MAX_BLINKS ? now + (NanoDuration)(BLINK_INTERVAL * 1_000_000) : (Clock)0;
		self.window.request_redraw();
	}
	self.look_at_tabs(now);
	self.update_timer();
}

<* Shows the cursor and starts from there, if it blinks at all. The caller updates the timer. *>
fn void TerminalApp.restart_blinking(&self)
{
	Terminal* terminal = &self.tab.pane.terminal;
	self.blinked_off = false;
	self.blinks = 0;
	bool blinks = self.focused && !terminal.modes.hide_cursor && (terminal.cursor_blink || terminal.modes.blink_cursor);
	self.blink = blinks ? clock::now() + (NanoDuration)(BLINK_INTERVAL * 1_000_000) : (Clock)0;
}

// ---- Keyboard ----

fn void TerminalApp.focus_changed(&self, bool focused) @dynamic
{
	self.focused = focused;
	self.focused_since = clock::now();
	self.title_bar.focused = focused;
	self.title_changed = self.frame();
	if (!self.tab.root.pane) self.marks_changed = self.frame();
	if (self.tab.pane.terminal.modes.focus_events) self.send(focused ? "\e[I" : "\e[O");
	self.restart_blinking();
	self.update_timer();
	self.window.request_redraw();
}

fn void TerminalApp.key_event(&self, KeyEvent* event) @dynamic
{
	if (self.servers.active() && !event.is_modifier())
	{
		if (event.pressed) self.own_key = event.code;
		if (event.pressed) self.hide_notice();
		self.panel_key(event);
		return;
	}
	if (event.is_modifier() && !self.servers.active()) self.find_link(event.modifiers);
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
	if (event.pressed && !event.is_modifier()) self.hide_notice();
	if (self.tab.pane.search.active && !event.is_modifier())
	{
		if (event.pressed) self.own_key = event.code;
		self.search_key(event);
		return;
	}
	if (self.tab.pane.connection && self.tab.pane.connection.lost)
	{
		self.lost_key(event);
		return;
	}
	long received = (long)clock::now();
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	self.tab.pane.terminal.encode_key(event, &bytes);
	self.send_typed(bytes.str_view(), received, event.pressed && !event.is_modifier());
}

<* From a dead key and a letter, or a compose sequence. *>
fn void TerminalApp.text_entered(&self, String text) @dynamic
{
	if (self.servers.active())
	{
		self.panel_text(text);
		return;
	}
	if (self.tab.pane.search.active)
	{
		self.enter_search_text(text);
		return;
	}
	long received = (long)clock::now();
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	self.tab.pane.terminal.encode_text(text, &bytes);
	self.send_typed(bytes.str_view(), received, true);
}

fn void TerminalApp.preedit_changed(&self, String text, int begin, int end) @dynamic
{
	if (self.servers.active())
	{
		self.panel_changed(text, begin, end);
		return;
	}
	if (self.tab.pane.search.active)
	{
		self.show_search(text, begin, end);
		return;
	}
	self.preedit.set(text, begin, end, self.tab.pane.terminal.ambiguous_width);
	if (self.preedit.active()) self.scroll_view(-self.tab.pane.terminal.view);
	self.tab.pane.terminal.refresh_row(self.tab.pane.terminal.cursor.y);
	self.window.request_redraw();
}

<* @param show_end : "Go back to the end of the text if something older is shown" *>
fn void TerminalApp.send_typed(&self, String bytes, long received, bool show_end)
{
	if (!bytes.len) return;
	if (show_end) self.scroll_view(-self.tab.pane.terminal.view);
	if (self.blink != (Clock)0 || self.blinks)
	{
		self.restart_blinking();
		self.update_timer();
		self.window.request_redraw();
	}
	self.send(bytes);
	if (!self.input.received) self.input = { .received = received, .written = (long)clock::now() };
}

<* Handles the keys that belong to the terminal itself. *>
fn bool TerminalApp.shortcut(&self, KeyEvent* event)
{
	Modifiers held = event.modifiers;
	if (self.tab_shortcut(event) || self.pane_shortcut(event)) return true;
	if (held.alt || held.logo) return false;
	if (held.shift && !held.ctrl)
	{
		switch (event.keysym)
		{
			case input::KEY_PAGE_UP:
			case input::KEY_KP_PAGE_UP:
				self.scroll_view(math::max(self.tab.pane.terminal.rows - 1, 1));
			case input::KEY_PAGE_DOWN:
			case input::KEY_KP_PAGE_DOWN:
				self.scroll_view(-(sz)math::max(self.tab.pane.terminal.rows - 1, 1));
			case input::KEY_HOME:
				self.scroll_view(self.tab.pane.terminal.grid.history);
			case input::KEY_END:
				self.scroll_view(-self.tab.pane.terminal.view);
			case input::KEY_INSERT:
				self.window.request_paste();
			default:
				return false;
		}
		return !self.tab.pane.terminal.in_alternate() || event.keysym == input::KEY_INSERT;
	}
	if (!held.ctrl) return false;
	switch (event.keysym)
	{
		case 'c':
		case 'C':
			if (!held.shift) return false;
			self.copy_selection();
		case 'f':
		case 'F':
			if (!held.shift) return false;
			self.open_search();
		case 'n':
		case 'N':
			if (!held.shift) return false;
			self.open_window();
		case 's':
		case 'S':
			if (!held.shift) return false;
			if (!event.repeated) self.open_servers();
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
		case input::KEY_F11:
			if (!held.shift) return false;
			self.window.toggle_fullscreen();
		case '0':
			self.set_font_size(self.config.font_size);
		default:
			return false;
	}
	return true;
}

<* Going to other tabs is only possible, and the keys are only taken from the program, if there are some. *>
fn bool TerminalApp.tab_shortcut(&self, KeyEvent* event)
{
	Modifiers held = event.modifiers;
	if (held.logo) return false;
	bool several = self.tab_count > 1;
	if (held.alt)
	{
		// Some layouts have digits only with Shift, there the place of the key counts.
		uint digit = event.keysym >= '0' && event.keysym <= '9' ? event.keysym : event.us_layout;
		if (!several || held.ctrl || held.shift || digit < '1' || digit > '9') return false;
		int position = (int)(digit - '1');
		if (position < self.tab_count) self.show_tab(self.tabs[position]);
		return true;
	}
	if (!held.ctrl) return false;
	switch (event.keysym)
	{
		case 't':
		case 'T':
			if (!held.shift) return false;
			// Not one after another while the keys are held.
			if (!event.repeated) self.open_tab();
		case 'w':
		case 'W':
			if (!held.shift) return false;
			if (!event.repeated) self.ask_to_close_pane(self.tab.pane);
		case 'd':
		case 'D':
			if (!held.shift) return false;
			if (!event.repeated) self.open_same();
		case input::KEY_TAB:
		case input::KEY_BACK_TAB:
			if (!several) return false;
			self.step_tab(held.shift ? -1 : 1);
		case input::KEY_PAGE_UP:
		case input::KEY_PAGE_DOWN:
			if (!several) return false;
			int step = event.keysym == input::KEY_PAGE_UP ? -1 : 1;
			if (held.shift)
			{
				self.move_tab(self.position_of(self.tab) + step);
			}
			else
			{
				self.step_tab(step);
			}
		default:
			return false;
	}
	return true;
}

fn void TerminalApp.set_font_size(&self, int size)
{
	self.view.font_size = math::clamp(size, config::MIN_FONT_SIZE, config::MAX_FONT_SIZE);
	self.window.request_redraw();
}

<* Selected text goes to the clipboard on request, and to the primary selection at once. *>
fn void TerminalApp.copy_selection(&self, bool primary = false)
{
	DString text;
	text.init(mem);
	defer text.free();
	self.tab.pane.terminal.copy_selection(&text);
	if (!text.len()) return;
	if (primary)
	{
		self.window.offer_primary(text.str_view());
	}
	else
	{
		self.window.copy_text(text.str_view());
	}
}

<* What is dropped goes to the pane below the pointer, which reports no other events during a drag. *>
fn void TerminalApp.dropped_at(&self, double x, double y) @dynamic
{
	self.pointer_x = x * self.view.scale.factor();
	self.pointer_y = y * self.view.scale.factor();
	self.point_to(self.pane_at_pointer());
	self.focus_pane(self.pointed);
}

fn void TerminalApp.uris_dropped(&self, String list) @dynamic
{
	DString arguments;
	arguments.init(mem);
	defer arguments.free();
	int refused = term::append_uris(list, &arguments);
	if (refused) log::warn("%d dropped files were left out, their names contain control characters", refused);
	if (arguments.len()) self.text_pasted(arguments.str_view());
}

fn void TerminalApp.text_pasted(&self, String text) @dynamic
{
	if (self.servers.active())
	{
		self.panel_text(text);
		return;
	}
	if (self.tab.pane.search.active)
	{
		self.enter_search_text(text);
		return;
	}
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	self.tab.pane.terminal.encode_paste(text, &bytes);
	self.scroll_view(-self.tab.pane.terminal.view);
	self.send(bytes.str_view());
}

fn void TerminalApp.scroll_view(&self, sz count) => self.scroll_pane(self.tab.pane, count);

fn void TerminalApp.scroll_pane(&self, Pane* pane, sz count)
{
	sz before = pane.terminal.view;
	pane.terminal.scroll_view(count);
	if (pane.terminal.view != before) self.window.request_redraw();
}

// ---- Pointer ----

fn void TerminalApp.pointer_event(&self, PointerEvent* event) @dynamic
{
	self.pointer_x = event.x * self.view.scale.factor();
	self.pointer_y = event.y * self.view.scale.factor();
	if (self.drag == NOTHING) self.point_to(self.pane_at_pointer());
	if (self.servers.active() && self.panel_pointer(event)) return;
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
			self.hover({}, false);
			self.show_link(0);
	}
}

// ---- Links ----

<* Looks for a link under the pointer. They only react while Ctrl is held. *>
fn void TerminalApp.find_link(&self, Modifiers held)
{
	uint link;
	Rect area = self.view.row_area(&self.pointed.place, 0, self.pointed.place.rows);
	if (held.ctrl && self.config.open_links && contains(area, self.pointer_x, self.pointer_y) && !self.reports_mouse())
	{
		Position cell = self.view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y);
		if (cell.x < self.pointed.terminal.columns && cell.y < self.pointed.terminal.rows) link = self.pointed.terminal.link_at(cell.x, cell.y - self.pointed.terminal.view);
	}
	self.show_link(link);
}

fn void TerminalApp.show_link(&self, uint link)
{
	if (link == self.pointed.hovered_link) return;
	self.pointed.hovered_link = link;
	self.pointed.terminal.touch_all();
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

<* Another window with the same options, in the directory of the program that receives input. *>
fn void TerminalApp.open_window(&self) => @pool()
{
	const String DELETED = " (deleted)";
	// After an update this is the new version. Without any file left, the running one can still be started.
	String program = pty::link_target(tmem, "/proc/self/exe");
	if (program.ends_with(DELETED)) program = program[:program.len - DELETED.len];
	String here = pty::link_target(tmem, "/proc/self/cwd");
	String[] command = mem::temp_array(String, self.arguments.len + 1);
	int count = 1;
	foreach (argument : self.arguments)
	{
		// Two windows must not write the same file.
		if (argument.starts_with("--frame-log=")) continue;
		foreach (option : (String[2]) { "--config=", "--font=" })
		{
			if (!argument.starts_with(option) || argument[option.len] == '/') continue;
			argument = string::tformat("%s%s/%s", option, here, argument[option.len..]);
			break;
		}
		command[count++] = argument;
	}
	String directory = self.tab.pane.directory(tmem);
	foreach (path : (String[2]) { program, "/proc/self/exe" })
	{
		command[0] = path;
		if (path.len && @ok(pty::launch(command[:count], directory))) return;
	}
	log::warn("cannot open another window");
}

fn bool TerminalApp.over_bar_area(&self)
{
	Rect track = self.view.bar_track(&self.pointed.place);
	// Reaches to the edge of the pane.
	track.x -= self.view.scale.pixels(2);
	Rect area = self.pointed.place.area;
	track.width = area.x + area.width - track.x;
	return self.pointed.thumb.height && contains(track, self.pointer_x, self.pointer_y);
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
	return self.pointed.terminal.modes.mouse != OFF && !self.window.held_modifiers().shift;
}

fn void TerminalApp.hover(&self, TitlePlace place, bool bar)
{
	if (place != self.title_bar.hovered)
	{
		self.title_bar.hovered = place;
		self.titles_changed();
	}
	if (bar != self.over_bar)
	{
		self.over_bar = bar;
		self.pointed.bar_changed = self.frame();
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
	self.hide_notice();
	Part* part = self.line_at_pointer();
	if (part)
	{
		if (event.button != input::BUTTON_LEFT) return;
		if (same_place)
		{
			self.clicks = 0;
			self.tab.root.balance();
			self.window.request_redraw();
			return;
		}
		Rect line = part.line();
		self.held_line = part;
		self.line_grip = part.stacked ? self.pointer_y - line.y : self.pointer_x - line.x;
		self.drag = LINE;
		return;
	}
	if (self.pointed != self.tab.pane)
	{
		self.focus_pane(self.pointed);
		// Like one that only activates the window.
		self.focused_since = clock::now();
	}
	if (event.button == input::BUTTON_LEFT && self.over_bar_area())
	{
		// Keep the grabbed point under the pointer. Outside of the thumb, center it there first.
		double grabbed = self.pointer_y - self.pointed.thumb.y;
		self.thumb_grip = grabbed >= 0 && grabbed < self.pointed.thumb.height ? grabbed : self.pointed.thumb.height / 2.0;
		self.drag = SCROLL_BAR;
		self.pointed.bar_changed = self.frame();
		self.window.request_redraw();
		self.drag_bar();
		return;
	}
	Position cell = view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y);
	if (self.reports_mouse())
	{
		int button = mouse_button(event.button);
		if (button == term::MOUSE_NONE) return;
		self.drag = REPORTED;
		self.drag_button = event.button;
		self.reported = cell;
		self.report_mouse(self.pointed, PRESS, button, cell);
		return;
	}
	if (event.button == input::BUTTON_MIDDLE) self.window.request_primary_paste();
	if (event.button != input::BUTTON_LEFT) return;
	self.find_link(self.window.held_modifiers());
	self.pressed_link = self.pointed.hovered_link;
	bool selected = self.pointed.terminal.selection.active;
	self.drag = SELECTION;
	Point point = self.pointed.terminal.point_at(cell.x, cell.y);
	if (self.window.held_modifiers().shift && selected)
	{
		self.pointed.terminal.extend_selection(point);
	}
	else
	{
		self.pointed.terminal.start_selection(point, self.clicks == 2 ? SelectionUnit.WORD : self.clicks == 3 ? SelectionUnit.LINE : SelectionUnit.CELL);
	}
	self.window.request_redraw();
}

<* Counts up to three clicks in a row on the same cell. *>
fn bool TerminalApp.count_click(&self)
{
	Position cell = self.view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y);
	Clock now = clock::now();
	bool again = self.clicks && (long)(now - self.clicked) < DOUBLE_CLICK_TIME && self.pointed == self.clicked_pane && cell.x == self.clicked_cell.x && cell.y == self.clicked_cell.y;
	self.clicks = again && self.clicks < 3 ? self.clicks + 1 : 1;
	self.clicked = now;
	self.clicked_cell = cell;
	self.clicked_pane = self.pointed;
	return again;
}

fn void TerminalApp.press_title(&self, PointerEvent* event, bool again)
{
	TitlePlace place = title_place_at(&self.view, self.pointer_x, self.pointer_y);
	Tab* tab = place.tab ? self.tabs[place.tab - 1] : null;
	switch (event.button)
	{
		case input::BUTTON_RIGHT:
			if (!self.view.bare) self.window.show_menu((int)event.x, (int)event.y);
		case input::BUTTON_MIDDLE:
			if (tab) self.ask_to_close(tab);
		case input::BUTTON_LEFT:
			if (place.button != NONE || place.cross)
			{
				self.pressed_place = place;
				return;
			}
			if (tab)
			{
				self.show_tab(tab);
				self.drag = TAB;
				return;
			}
			if (self.view.bare) return;
			if (again)
			{
				self.clicks = 0;
				self.window.toggle_maximized();
				return;
			}
			self.window.begin_move();
	}
}

fn void TerminalApp.release(&self, PointerEvent* event)
{
	TitlePlace pressed = self.pressed_place;
	if (event.button == input::BUTTON_LEFT && pressed != (TitlePlace) {})
	{
		self.pressed_place = {};
		if (pressed != title_place_at(&self.view, self.pointer_x, self.pointer_y)) return;
		if (pressed.cross)
		{
			self.ask_to_close(self.tabs[pressed.tab - 1]);
			return;
		}
		switch (pressed.button)
		{
			case MINIMIZE: self.window.minimize();
			case MAXIMIZE: self.window.toggle_maximized();
			case CLOSE:    self.close_requested();
			case NEW_TAB:  self.open_tab();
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
			self.report_mouse(self.pointed, RELEASE, mouse_button(event.button), self.view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y));
		case SCROLL_BAR:
			self.pointed.bar_changed = self.frame();
			self.window.request_redraw();
		case SELECTION:
			self.autoscroll = (Clock)0;
			self.update_timer();
			if (self.pointed.terminal.selection.active)
			{
				self.copy_selection(primary: true);
				break;
			}
			if (self.pressed_link)
			{
				self.find_link(self.window.held_modifiers());
				if (self.pointed.hovered_link == self.pressed_link) open_link(self.pointed.terminal.link_uri(self.pressed_link));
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
	Terminal* terminal = &self.pointed.terminal;
	if (terminal.in_alternate() || terminal.view || (long)(clock::now() - self.focused_since) < FOCUS_CLICK_TIME) return;
	if (!self.pointed.pty.in_foreground()) return;
	Position cell = self.view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y);
	int distance = terminal.distance_from_cursor(terminal.point_at(cell.x, cell.y));
	if (!distance) return;
	KeyEvent key = { .keysym = distance < 0 ? input::KEY_LEFT : input::KEY_RIGHT, .pressed = true };
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	for (int i = 0; i < math::abs(distance); i++) terminal.encode_key(&key, &bytes);
	self.send_to(self.pointed, bytes.str_view());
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
		case TAB:
			int over = title_place_at(&self.view, self.pointer_x, self.view.title_height / 2.0).tab;
			if (over && self.tabs[over - 1] != self.tab) self.move_tab(over - 1);
			return;
		case LINE:
			self.drag_line();
			return;
		default:
			break;
	}
	Position cell = self.view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y);
	bool inside = self.pointer_y >= self.view.title_height;
	if (self.drag == REPORTED || (inside && self.reports_mouse()))
	{
		if (cell.x != self.reported.x || cell.y != self.reported.y)
		{
			self.reported = cell;
			self.report_mouse(self.pointed, MOVE, self.drag == REPORTED ? mouse_button(self.drag_button) : term::MOUSE_NONE, cell);
		}
	}
	self.find_link(self.window.held_modifiers());
	bool bar = self.over_bar_area();
	self.hover(title_place_at(&self.view, self.pointer_x, self.pointer_y), bar);
	ZString cursor = inside && !bar && !self.reports_mouse() ? (ZString)"text" : (ZString)"default";
	if (self.pointed.hovered_link) cursor = "pointer";
	Part* part = self.line_at_pointer();
	if (part) cursor = part.stacked ? "row-resize" : "col-resize";
	if (try edge = self.edge_at(event)) cursor = resize_cursor(edge);
	self.window.set_cursor(cursor);
}

fn void TerminalApp.drag_bar(&self)
{
	sz view = self.view.view_for_thumb(&self.pointed.place, &self.pointed.terminal, self.pointer_y - self.thumb_grip);
	self.scroll_pane(self.pointed, view - self.pointed.terminal.view);
}

fn void TerminalApp.drag_selection(&self)
{
	Terminal* terminal = &self.pointed.terminal;
	Rect area = self.view.row_area(&self.pointed.place, 0, self.pointed.place.rows);
	// Beyond the edge, the text scrolls as long as the pointer stays there.
	bool above = self.pointer_y < area.y;
	int bottom = area.y + area.height;
	bool below = self.pointer_y >= bottom;
	if (above || below)
	{
		if (self.autoscroll == (Clock)0)
		{
			self.scroll_pane(self.pointed, above ? 1 : -1);
			self.autoscroll = clock::now() + (NanoDuration)(AUTOSCROLL_INTERVAL * 1_000_000);
			self.update_timer();
		}
	}
	else if (self.autoscroll != (Clock)0)
	{
		self.autoscroll = (Clock)0;
		self.update_timer();
	}
	Position cell = self.view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y);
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

fn void TerminalApp.report_mouse(&self, Pane* pane, MouseAction action, int button, Position cell)
{
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	pane.terminal.encode_mouse(action, button, cell.x, cell.y, self.window.held_modifiers(), &bytes);
	self.send_to(pane, bytes.str_view());
}

fn void TerminalApp.wheel(&self, PointerEvent* event)
{
	Terminal* terminal = &self.pointed.terminal;
	int lines = event.scroll_steps * LINES_PER_WHEEL_STEP;
	if (!event.scroll_steps)
	{
		// Collect small movements until they make up a line.
		self.scroll_rest += event.scroll_distance * self.view.scale.factor() / self.view.cell_height;
		lines = (int)self.scroll_rest;
		self.scroll_rest -= lines;
	}
	if (!lines) return;
	if (self.pointer_y < self.view.title_height)
	{
		if (self.tab_count > 1) self.step_tab(lines < 0 ? -1 : 1);
		return;
	}
	if (self.window.held_modifiers().ctrl)
	{
		self.set_font_size(self.view.font_size + (lines < 0 ? 1 : -1));
		return;
	}
	if (self.reports_mouse())
	{
		int count = event.scroll_steps ? math::abs(event.scroll_steps) : math::abs(lines);
		Position cell = self.view.cell_at(&self.pointed.place, self.pointer_x, self.pointer_y);
		for (int i = 0; i < count; i++) self.report_mouse(self.pointed, PRESS, lines < 0 ? term::MOUSE_WHEEL_UP : term::MOUSE_WHEEL_DOWN, cell);
		return;
	}
	if (!terminal.in_alternate())
	{
		self.scroll_pane(self.pointed, -(sz)lines);
		return;
	}
	if (terminal.modes.no_alternate_scroll) return;
	// Pagers and editors without mouse support scroll with the arrow keys.
	KeyEvent key = { .keysym = lines < 0 ? input::KEY_UP : input::KEY_DOWN, .pressed = true };
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	for (int i = 0; i < math::abs(lines); i++) terminal.encode_key(&key, &bytes);
	self.send_to(self.pointed, bytes.str_view());
}
