<* Several tabs in one window, of which one is shown. *>
module bt::app;
import std::math @norecurse, std::time;
import bt::config, bt::pty, bt::text;

const int MAX_TABS = MAX_PANES;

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
	<* How its panes divide the room. *>
	Part* root;
	<* The one that receives input. *>
	Pane* pane;
	<* Only that one is shown, in the whole window. *>
	bool zoomed;
	TabMark mark;
	<* When it was hidden. *>
	Clock left;
	<* A deadline, 0 if there is none. *>
	Clock quiet;
}

<* Of the GNU C library: gives free memory back to the system, also such between memory in use. *>
extern fn CInt malloc_trim(sz padding) @private;

fn Clock after(long milliseconds) @private => clock::now() + (NanoDuration)(milliseconds * 1_000_000);

// ---- Opening and closing ----

<* Starts a program in a new tab at the end, which is not shown yet. An empty command is the shell. *>
fn Tab*? TerminalApp.add_tab(&self, String[] command, String directory, int columns, int rows, Problems* problems = null)
{
	Pane* pane = mem::new(Pane);
	if (catch err = self.start_pane(pane, command, directory, columns, rows, problems))
	{
		pane.free();
		return err~;
	}
	Tab* tab = mem::new(Tab, { .root = new_part(pane), .pane = pane });
	pane.tab = tab;
	self.tabs[self.tab_count++] = tab;
	return tab;
}

<*
 A shell in the directory of the program that receives input, or a connection to a server.
 @param connection : "Belongs to the new pane or is freed. Null for a shell"
*>
fn void TerminalApp.open_tab(&self, Connection* connection = null) => @pool()
{
	if (!self.has_room())
	{
		free_connection(connection);
		return;
	}
	self.view.show_tabs(self.tab_count + 1);
	String[] command = connection ? connection.command : shell_command(self.config);
	String directory = connection ? connection.directory : self.tab.pane.directory(tmem);
	Place place = self.view.place_below(self.view.whole.area, self.view.server_line(connection));
	Tab*? tab = self.add_tab(command, directory, place.columns, place.rows);
	if (catch tab)
	{
		self.view.show_tabs(self.tab_count);
		self.show_notice(connection ? "ssh cannot be started." : "The shell cannot be started.");
		free_connection(connection);
		return;
	}
	tab.pane.connection = connection;
	self.watch(tab.pane);
	foreach (pane : self.panes[:self.pane_count]) pane.find_label();
	self.show_tab(tab);
}

<* Hides the present tab. *>
fn void TerminalApp.show_tab(&self, Tab* tab)
{
	if (tab == self.tab) return;
	ulong frame = self.frame();
	self.leave_pane();
	self.clicks = 0;
	self.tab.left = clock::now();
	self.tab = tab;
	tab.mark = NOTHING;
	tab.quiet = (Clock)0;
	self.show_panes(frame);
	self.enter_pane();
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

<* Closes a tab of which the user knows what is lost: if programs run, the first time only says so. *>
fn void TerminalApp.ask_to_close(&self, Tab* tab) => @pool()
{
	int busy;
	String program;
	foreach (pane : self.panes[:self.pane_count])
	{
		if (pane.tab != tab || !pane.busy()) continue;
		busy++;
		program = pane.pty.program(tmem);
	}
	if (busy && self.closing != tab)
	{
		if (busy == 1)
		{
			self.show_notice(string::tformat("%s is still running. Close the tab again to end it.", program.len ? program : "A program"));
		}
		else
		{
			self.show_notice(string::tformat("%d programs are still running. Close the tab again to end them.", busy));
		}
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
	if (self.closing == tab || (self.closing_pane && self.closing_pane.tab == tab)) self.hide_notice();
	// The others move while a button may be held.
	self.pressed_place = {};
	for (int i = self.pane_count; i-- > 0;) if (self.panes[i].tab == tab) self.end_pane(self.panes[i]);
	tab.root.free();
	mem::free(tab);
	// Its history was a large part of all memory in use, and lies between other things.
	malloc_trim(0);
	if (self.view.show_tabs(self.tab_count)) self.layout_changed = self.frame();
	self.arrange_panes();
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
	foreach (pane : self.panes[:self.pane_count]) if (pane.busy()) busy++;
	if (self.pane_count == 1 || !busy || self.closing_window)
	{
		self.window.request_close();
		return;
	}
	self.show_notice(string::tformat(busy == 1 ? "%d program is still running. Close the window again to end it." : "%d programs are still running. Close the window again to end them.", busy));
	self.closing_window = true;
}

// ---- Titles and marks ----

<* That of the pane that receives input. If it hides others, it says how many. Possibly in temporary memory. *>
fn String TerminalApp.title_of(&self, Tab* tab)
{
	Pane* pane = tab.pane;
	String title = self.pane_count > 1 && pane.label_length ? (String)pane.label[:pane.label_length] : "baremTTY";
	if (pane.connection) title = pane.connection.name;
	if (pane.terminal.title_length) title = pane.terminal.title();
	if (!tab.zoomed) return title;
	int hidden = -1;
	foreach (each : self.panes[:self.pane_count]) if (each.tab == tab) hidden++;
	return string::tformat("%s (+%d)", title, hidden);
}

<* The bar has to be drawn again. *>
fn void TerminalApp.titles_changed(&self)
{
	self.title_changed = self.frame();
	if (self.view.title_height) self.window.request_redraw();
}

<* Tells the compositor the title. Programs and directories can have names that are not UTF-8, which it must not get. *>
fn void TerminalApp.announce_title(&self) => @pool()
{
	String title = self.title_of(self.tab);
	DString clean;
	clean.init(mem);
	defer clean.free();
	while (title.len) clean.append_char32((Char32)text::next_codepoint(&title));
	self.window.set_title(clean.str_view());
}

<* A program in a hidden tab has printed something. *>
fn void TerminalApp.mark_output(&self, Tab* tab)
{
	if ((long)tab.left.to_now() < LEAVING_TIME * 1_000_000) return;
	tab.quiet = after(QUIET_TIME);
	if (tab.mark == WORKING || tab.mark == BELL) return;
	tab.mark = WORKING;
	self.titles_changed();
}

<* Handles the deadlines of all tabs and panes. *>
fn void TerminalApp.look_at_tabs(&self, Clock now)
{
	foreach (tab : self.tabs[:self.tab_count])
	{
		if (tab.quiet == (Clock)0 || now < tab.quiet) continue;
		tab.quiet = (Clock)0;
		if (tab.mark != WORKING) continue;
		tab.mark = QUIET;
		self.titles_changed();
	}
	foreach (pane : self.panes[:self.pane_count])
	{
		if (pane.look == (Clock)0 || now < pane.look) continue;
		pane.look = (Clock)0;
		if (!pane.find_label() || pane != pane.tab.pane) continue;
		self.titles_changed();
		if (pane.tab == self.tab) self.announce_title();
	}
}

// ---- Notices ----

<* Says something in the last row of the window until the next key. *>
fn void TerminalApp.show_notice(&self, String text)
{
	self.hide_notice();
	self.notice_length = (int)math::min(text.len, (sz)self.notice.len);
	// Names of programs can contain anything.
	foreach (i, c : text[:self.notice_length]) self.notice[i] = c < ' ' || c >= 0x7F ? '?' : c;
	self.layout_changed = self.frame();
	self.window.request_redraw();
}

<* Without the notice the answer to it is gone, too. *>
fn void TerminalApp.hide_notice(&self)
{
	self.closing = null;
	self.closing_pane = null;
	self.closing_window = false;
	if (!self.notice_length) return;
	self.notice_length = 0;
	self.layout_changed = self.frame();
	self.window.request_redraw();
}
