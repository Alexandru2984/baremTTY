<* Several programs in one window, of which one is shown. *>
module bt::app;
import std::core::log, std::math @norecurse, std::os::env, std::time;
import bt::config, bt::term, bt::pty, bt::text, bt::platform::wayland;

const int MAX_TABS = 32;
// Two descriptors for each one, and one for each program that was told to end.
$assert 3 * MAX_TABS <= wayland::MAX_WATCHED;

<* A hidden program has finished something, or waits for an answer, if it prints nothing for this long. In milliseconds. *>
const long QUIET_TIME @private = 3000;
<* What a program prints when it loses the focus is no news. *>
const long LEAVING_TIME @private = 300;
<* How long after some output the program and its directory are looked up. *>
const long LABEL_DELAY @private = 150;

<* What has happened in a tab since it was shown last. *>
enum TabMark
{
	NOTHING,
	<* The program prints something. *>
	WORKING,
	<* It has printed something and then nothing for a while. *>
	QUIET,
	<* It has rung the bell. *>
	BELL,
}

struct Tab
{
	Terminal terminal;
	Pty pty;
	SearchBar search;
	<* Runs the command of the command line, whose exit status is passed on, and not a shell. *>
	bool command;
	TabMark mark;
	<* What runs where. For programs that give themselves no title, and only up to date if there are several tabs. *>
	char[128] label;
	int label_length;

	<* When it was hidden. *>
	Clock left;
	<* Deadlines, 0 if there is none. *>
	Clock quiet;
	Clock look;
}

fn void Tab.free(&self)
{
	self.search.free();
	self.pty.close();
	self.terminal.free();
	mem::free(self);
}

<* Whether something would be lost with the tab. A shell that waits for a command is not worth a question. *>
fn bool Tab.busy(&self) => self.command || !self.pty.in_foreground();

<* Finds out what runs where. Returns whether that is something new. *>
fn bool Tab.find_label(&self) => @pool()
{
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
	if (self.busy()) label = string::tformat(directory.len ? "%s · %s" : "%s", self.pty.program(tmem), directory);
	int length = (int)math::min(label.len, (sz)self.label.len);
	while (length < label.len && length > 0 && label[length] & 0xC0 == 0x80) length--;
	label = label[:length];
	if (label == (String)self.label[:self.label_length]) return false;
	self.label[:length] = label[..];
	self.label_length = length;
	return true;
}

<* Of the GNU C library: gives free memory back to the system, also such between memory in use. *>
extern fn CInt malloc_trim(sz padding) @private;

fn Clock after(long milliseconds) @private => clock::now() + (NanoDuration)(milliseconds * 1_000_000);

// ---- Opening and closing ----

<* Starts a program in a new tab at the end, which is not shown yet. An empty command is the shell. *>
fn Tab*? TerminalApp.add_tab(&self, String[] command, String directory, int columns, int rows, Problems* problems = null)
{
	Tab* tab = mem::new(Tab);
	start_terminal(&tab.terminal, self.config, columns, rows);
	if (problems) print_problems(&tab.terminal, problems);
	Pty? pty = pty::spawn(command, columns, rows, self.config.term, VERSION, directory);
	if (catch err = pty)
	{
		tab.free();
		return err~;
	}
	tab.pty = pty;
	self.tabs[self.tab_count++] = tab;
	return tab;
}

fn void TerminalApp.watch(&self, Tab* tab)
{
	self.window.watch(tab.pty.master);
	self.window.watch(tab.pty.process);
}

<* A shell in the directory of the program that receives input. *>
fn void TerminalApp.open_tab(&self) => @pool()
{
	if (self.tab_count == MAX_TABS)
	{
		self.show_notice(string::tformat("More than %d tabs are not possible.", MAX_TABS));
		return;
	}
	self.view.show_tabs(self.tab_count + 1);
	Tab*? tab = self.add_tab(shell_command(self.config), self.tab.pty.directory(tmem), self.view.columns, self.view.rows);
	if (catch tab)
	{
		self.view.show_tabs(self.tab_count);
		self.show_notice("The shell cannot be started.");
		return;
	}
	self.watch(tab);
	foreach (each : self.tabs[:self.tab_count]) each.find_label();
	self.show_tab(tab);
}

<* Hides the present tab. *>
fn void TerminalApp.show_tab(&self, Tab* tab)
{
	Tab* last = self.tab;
	if (tab == last) return;
	// Nothing that was begun in one tab goes on in another.
	if (self.drag == REPORTED) self.report_mouse(RELEASE, mouse_button(self.drag_button), self.reported);
	if (self.focused && last.terminal.modes.focus_events) self.send("\e[O");
	self.drag = NOTHING;
	self.autoscroll = (Clock)0;
	self.clicks = 0;
	self.scroll_rest = 0;
	self.view.hovered_link = 0;
	self.pressed_link = 0;
	self.preedit = {};
	self.input = {};
	self.answered_input = {};
	self.hide_notice();
	last.left = clock::now();

	self.tab = tab;
	tab.mark = NOTHING;
	tab.quiet = (Clock)0;
	tab.terminal.continue_from(last.terminal.frame);
	self.layout_changed = tab.terminal.frame;
	self.show_anyway = tab.terminal.modes.synchronized ? after(SYNCHRONIZED_LIMIT) : (Clock)0;
	if (self.focused && tab.terminal.modes.focus_events) self.send("\e[I");
	self.announce_title();
	self.restart_blinking();
	self.update_timer();
	self.window.request_redraw();
}

fn int TerminalApp.position_of(&self, Tab* tab)
{
	foreach (int i, each : self.tabs[:self.tab_count]) if (each == tab) return i;
	return -1;
}

<* Goes to one of the next or previous tabs, and from the last to the first. *>
fn void TerminalApp.step_tab(&self, int steps)
{
	int position = (self.position_of(self.tab) + steps) % self.tab_count;
	self.show_tab(self.tabs[position < 0 ? position + self.tab_count : position]);
}

<* Moves the present tab to another position. *>
fn void TerminalApp.move_tab(&self, int position)
{
	if (position < 0 || position >= self.tab_count) return;
	int from = self.position_of(self.tab);
	int step = position < from ? -1 : 1;
	for (int i = from; i != position; i += step) self.tabs[i] = self.tabs[i + step];
	self.tabs[position] = self.tab;
	self.titles_changed();
}

<* Closes a tab of which the user knows what is lost: if a program runs, the first time only says so. *>
fn void TerminalApp.ask_to_close(&self, Tab* tab) => @pool()
{
	if (self.closing != tab && tab.busy())
	{
		String program = tab.pty.program(tmem);
		self.show_notice(string::tformat("%s is still running. Close the tab again to end it.", program.len ? program : "A program"));
		self.closing = tab;
		return;
	}
	self.close_tab(tab);
}

<* Closes the window with the last tab. *>
fn void TerminalApp.close_tab(&self, Tab* tab)
{
	if (self.tab_count == 1)
	{
		self.window.request_close();
		return;
	}
	int position = self.position_of(tab);
	if (tab == self.tab) self.show_tab(self.tabs[position + 1 < self.tab_count ? position + 1 : position - 1]);
	for (int i = position; i < self.tab_count - 1; i++) self.tabs[i] = self.tabs[i + 1];
	self.tab_count--;
	if (self.closing == tab) self.hide_notice();
	// The others move while a button may be held.
	self.pressed_place = {};

	self.window.unwatch(tab.pty.master);
	tab.pty.hang_up();
	if (!tab.pty.ended() && self.leaving_count < MAX_TABS)
	{
		// Its end is still to come, see descriptor_ready().
		self.leaving[self.leaving_count++] = tab.pty;
		tab.pty = {};
	}
	else
	{
		self.window.unwatch(tab.pty.process);
	}
	tab.free();
	// Its history was a large part of all memory in use, and lies between other things.
	malloc_trim(0);
	if (self.view.show_tabs(self.tab_count)) self.layout_changed = self.tab.terminal.frame;
	self.titles_changed();
	self.announce_title();
}

<* Collects the status of a program whose tab was closed before. *>
fn void TerminalApp.forget_program(&self, CInt descriptor)
{
	foreach (i, &pty : self.leaving[:self.leaving_count])
	{
		if (pty.process != descriptor || !pty.ended()) continue;
		self.window.unwatch(descriptor);
		pty.close();
		self.leaving[i] = self.leaving[--self.leaving_count];
		return;
	}
}

<* One program ends with the window like in every terminal, but nobody thinks of all that are hidden. *>
fn void TerminalApp.close_requested(&self) @dynamic => @pool()
{
	int busy;
	foreach (tab : self.tabs[:self.tab_count]) if (tab.busy()) busy++;
	if (self.tab_count == 1 || !busy || self.closing_window)
	{
		self.window.request_close();
		return;
	}
	self.show_notice(string::tformat(busy == 1 ? "%d program is still running. Close the window again to end it." : "%d programs are still running. Close the window again to end them.", busy));
	self.closing_window = true;
}

// ---- Titles and marks ----

fn String TerminalApp.title_of(&self, Tab* tab)
{
	if (tab.terminal.title_length) return tab.terminal.title();
	return self.tab_count > 1 && tab.label_length ? (String)tab.label[:tab.label_length] : "baremTTY";
}

<* The bar has to be drawn again. *>
fn void TerminalApp.titles_changed(&self)
{
	self.title_changed = self.tab.terminal.frame;
	if (self.view.title_height) self.window.request_redraw();
}

<* Tells the compositor the title. Programs and directories can have names that are not UTF-8, which it must not get. *>
fn void TerminalApp.announce_title(&self)
{
	String title = self.title_of(self.tab);
	DString clean;
	clean.init(mem);
	defer clean.free();
	while (title.len) clean.append_char32((Char32)text::next_codepoint(&title));
	self.window.set_title(clean.str_view());
}

<* A hidden program has printed something. *>
fn void TerminalApp.mark_output(&self, Tab* tab)
{
	if ((long)tab.left.to_now() < LEAVING_TIME * 1_000_000) return;
	tab.quiet = after(QUIET_TIME);
	if (tab.mark == WORKING || tab.mark == BELL) return;
	tab.mark = WORKING;
	self.titles_changed();
}

<* Handles the deadlines of all tabs. *>
fn void TerminalApp.look_at_tabs(&self, Clock now)
{
	foreach (tab : self.tabs[:self.tab_count])
	{
		if (tab.quiet != (Clock)0 && now >= tab.quiet)
		{
			tab.quiet = (Clock)0;
			if (tab.mark == WORKING)
			{
				tab.mark = QUIET;
				self.titles_changed();
			}
		}
		if (tab.look == (Clock)0 || now < tab.look) continue;
		tab.look = (Clock)0;
		if (!tab.find_label()) continue;
		self.titles_changed();
		if (tab == self.tab) self.announce_title();
	}
}

// ---- Notices ----

<* Says something in the last row until the next key. *>
fn void TerminalApp.show_notice(&self, String text)
{
	self.hide_notice();
	self.notice_length = (int)math::min(text.len, (sz)self.notice.len);
	// Names of programs can contain anything.
	foreach (i, c : text[:self.notice_length]) self.notice[i] = c < ' ' || c >= 0x7F ? '?' : c;
	self.tab.terminal.touch_all();
	self.window.request_redraw();
}

<* Without the notice the answer to it is gone, too. *>
fn void TerminalApp.hide_notice(&self)
{
	self.closing = null;
	self.closing_window = false;
	if (!self.notice_length) return;
	self.notice_length = 0;
	self.tab.terminal.touch_all();
	self.window.request_redraw();
}
