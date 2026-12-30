<*
 Panes in which `ssh` runs instead of a shell. The terminal knows what was started there, so it can do the same again: next to it,
 or in the same pane after the connection was lost.
*>
module bt::app;
import std::time;
import bt::ssh, bt::pty, bt::input, bt::term;

struct Connection
{
	<* What people call the server. *>
	String name;
	String[] command;
	<* Where the command starts, which matters for relative paths in it. *>
	String directory;
	uint color;
	bool colored;
	<* `ssh` has ended, and the pane waits for the user to decide. *>
	bool lost;
}

<* In logical pixels, the height of the line in the color of a server. *>
const int SERVER_LINE @private = 4;

fn Connection* new_connection(String name, String[] command, String directory, Server* look) @private
{
	Connection* connection = mem::new(Connection, { .name = name.copy(mem), .directory = directory.copy(mem) });
	connection.command = mem::new_array(String, command.len);
	foreach (i, word : command) connection.command[i] = word.copy(mem);
	if (look)
	{
		connection.color = look.color;
		connection.colored = look.colored;
	}
	return connection;
}

<* The parameter may be null. *>
fn void free_connection(Connection* connection)
{
	if (!connection) return;
	mem::free(connection.name.ptr);
	mem::free(connection.directory.ptr);
	foreach (word : connection.command) mem::free(word.ptr);
	mem::free(connection.command);
	mem::free(connection);
}

<*
 Whether the end of `ssh` was an accident. It ends with 255 if something was wrong with the connection, and otherwise
 with the status of the shell on the other side. Ctrl+C at the question for a password is no accident.
*>
fn bool Pane.is_lost(&self)
{
	const int INTERRUPTED = 2;
	Pty* pty = &self.pty;
	return self.connection && (pty.ending_signal ? pty.ending_signal != INTERRUPTED : pty.exit_status == 255);
}

<* Where something else starts if it is opened from this pane. *>
fn String Pane.directory(&self, Allocator allocator)
{
	String directory = self.pty.directory(allocator);
	return !directory.len && self.connection ? self.connection.directory : directory;
}

<* Everything that was printed stays, and a line below it says how it goes on. *>
fn void TerminalApp.lose_connection(&self, Pane* pane) => @pool()
{
	self.window.unwatch(pane.pty.master);
	self.window.unwatch(pane.pty.process);
	pane.pty.close();
	pane.connection.lost = true;
	pane.terminal.prepare_next();
	pane.terminal.feed(string::tformat("\e[33mThe connection to %s has ended. Enter connects again, Ctrl+D closes this.\e[m\r\n", pane.connection.name));
	pane.terminal.reply.clear();
	pane.show_anyway = (Clock)0;
	if (pane.tab != self.tab) self.mark_output(pane.tab);
	self.titles_changed();
	self.update_timer();
	self.window.request_redraw();
}

fn void TerminalApp.connect_again(&self, Pane* pane)
{
	Connection* connection = pane.connection;
	Terminal* terminal = &pane.terminal;
	Pty? pty = pty::spawn(connection.command, terminal.columns, terminal.rows, self.config.term, VERSION, connection.directory);
	if (catch pty)
	{
		self.show_notice("ssh cannot be started.");
		return;
	}
	pane.pty = pty;
	pane.pty.resize(terminal.columns, terminal.rows, terminal.columns * terminal.cell_width, terminal.rows * terminal.cell_height);
	connection.lost = false;
	self.watch(pane);
	self.scroll_pane(pane, -terminal.view);
}

<* Keys in a pane without a program. *>
fn void TerminalApp.lost_key(&self, KeyEvent* event)
{
	if (!event.pressed) return;
	// The release would be the first thing the next program gets.
	self.own_key = event.code;
	Pane* pane = self.tab.pane;
	switch (event.keysym)
	{
		case input::KEY_RETURN:
		case input::KEY_KP_ENTER:
			if (!event.repeated) self.connect_again(pane);
		case 'd':
		case 'D':
			if (event.modifiers.ctrl) self.close_pane(pane);
		default:
			break;
	}
}

enum Where
{
	IN_TAB,
	AT_THE_RIGHT,
	BELOW,
}

fn void TerminalApp.connect(&self, Server* server, bool ask_alive, Where place) => @pool()
{
	Connection* connection = new_connection(server.name, server.command(ask_alive), self.tab.pane.directory(tmem), server);
	if (place == IN_TAB)
	{
		self.open_tab(connection);
	}
	else
	{
		self.open_pane(place == BELOW, connection);
	}
}

<*
 Finds out how the user has called `ssh` in this pane.
 @return "Whether `ssh` runs there. The login is empty if it does more than to log in"
*>
fn bool Pane.typed_login(&self, Login* login)
{
	*login = {};
	if (self.connection || self.pty.program(tmem) != "ssh") return false;
	if (!ssh::read_login(self.pty.arguments(tmem), login)) *login = {};
	return true;
}

<* Another tab on the same server, however the connection has come about. *>
fn void TerminalApp.open_same(&self) => @pool()
{
	Pane* pane = self.tab.pane;
	Connection* known = pane.connection;
	if (known)
	{
		Server look = { .color = known.color, .colored = known.colored };
		self.open_tab(new_connection(known.name, known.command, pane.directory(tmem), &look));
		return;
	}
	Login login;
	if (!pane.typed_login(&login))
	{
		self.show_notice("No connection to a server is in this pane.");
		return;
	}
	if (!login.command.len)
	{
		self.show_notice("This ssh does more than to log in, so it is not started a second time.");
		return;
	}
	Book book;
	defer book.free();
	book.read();
	Server* server = book.find(&login.server);
	self.open_tab(new_connection(server ? server.name : login.server.name, login.command, pane.directory(tmem), server));
}
