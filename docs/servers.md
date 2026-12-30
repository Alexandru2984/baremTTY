# Servers

**Ctrl+Shift+S** opens a list of the servers that you can reach over SSH. Type a part of the name or the address, press Enter, and a
new tab is connected. baremTTY only starts the `ssh` of your system for that: keys, passwords and agents stay with it.

## The list

It shows two kinds of servers:

- those with a name in `~/.ssh/config` and `/etc/ssh/ssh_config`, including the files that these include. They are marked with `ssh`.
  Patterns such as `*.example.org` are no names, and blocks with `Match` are not looked at.
- those that you have added in baremTTY, which are in [a file of its own](#the-file).

| Key or mouse | Effect |
|---|---|
| Letters | show only servers with these words in the name, user or address |
| Up, Down, Page Up, Page Down, Home, End, wheel | go to another one. At first it is the one to which the pane is connected |
| Enter, click | connect in a new tab |
| Ctrl+Shift+O, Ctrl+Shift+E | connect in a new [pane](terminal.md#panes), at the right side or below |
| Ctrl+N | add a server |
| Ctrl+E | change it |
| Delete, twice | remove it |
| Escape, Ctrl+Shift+S, click outside | close the list |

What you type can also be an address that is not in the list, like `root@203.0.113.7:2222`. The last line then offers to connect to it,
and Ctrl+N makes an entry of it. If you have already typed `ssh` by hand in the pane, Ctrl+N begins with the server of this command.

## Adding one

Only the address is necessary. An empty name becomes the address, and for everything else that is empty `ssh` decides as always.
The address may also contain the user and the port. Tab goes to the next field, Enter saves, Escape goes back.

**Key** is the path of a private key. The arrows to the left and right go through those in `~/.ssh` that have a public key next to them.
baremTTY never opens a key, it only passes the path to `ssh -i`, and then only this key is tried.

**Color** marks the server, for example red for production. The tab gets a stripe and the pane a line in this color. Servers from the
configuration of `ssh` can have a color too; everything else about them is changed where it is written, and never by baremTTY.

## When the connection breaks

If `ssh` could not connect, or the connection was lost, the tab stays with everything in it:

```
The connection to web has ended. Enter connects again, Ctrl+D closes this.
```

What ran on the server is gone with the connection, unless it was started inside of something like tmux. A login that ends in an
ordinary way, with `exit` for example, closes the tab or pane like a shell does, whatever its status is. `ssh` reports its own failures
with status 255, so a shell on the server that ends with exactly 255 looks the same.

`ssh` notices only late that the other side does not answer any more. Unless your configuration mentions `ServerAliveInterval`,
servers from the list are asked for a sign of life every 15 seconds, and after three without an answer the connection has ended.

## The same server again

**Ctrl+Shift+D** opens another tab on the server of the present pane. This also works if you have typed `ssh` by hand: the options are
the same, but forwarded ports are left out, because only one connection can have them. If the command does more than to log in, such as
`ssh web reboot`, it is never repeated. The new tab has the name and the color from the list, and stays after a lost connection. The one
in which you have typed `ssh` has neither: there you are back in your own shell.

## The file

`~/.config/baremtty/servers.toml`, or in `$XDG_CONFIG_HOME/baremtty`. It has the [format of the settings](configuration.md#the-format) and
can be written by hand; it is read each time the list opens.

```toml
[web]
address = "203.0.113.7"
user = "deploy"
port = 2222
key = "~/.ssh/work"
color = "#c94f4f"

# A name from ~/.ssh/config that only gets a color.
[backup]
color = "#5fb36b"
```

A change in the list only touches the table of this server; other tables and your comments between them stay. Comments inside of the
table that is changed are lost. The file is replaced as a whole, so it is never half written, and a symbolic link stays one. A new one
is readable by you only. The list shows the first mistake in the file, and leaves out only what is wrong.

There are no passwords in this file, and there is no place for them. It can be copied to another computer or kept with other
configuration files.
