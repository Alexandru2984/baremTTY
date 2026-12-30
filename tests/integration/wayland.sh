#!/usr/bin/env bash
# Runs baremtty inside private headless sway instances and checks what it draws and reports.
#
# usage: tests/integration/wayland.sh <baremtty binary> [scenario...]
#
# Every scenario gets its own compositor and XDG_RUNTIME_DIR, so the scenarios run in parallel
# and never touch the desktop session. Needs sway, grim, wtype, wl-clipboard and python3;
# valgrind and qemu-user are optional.
#
# shellcheck disable=SC2329,SC2016  # scenarios are called by name, inner scripts are quoted
set -uo pipefail
export LC_ALL=C.UTF-8 # typed text is not limited to ASCII

here=$(cd "$(dirname "$0")" && pwd)
app=$(realpath "${1:?usage: wayland.sh <baremtty binary> [scenario...]}")
shift
scenarios=("$@")
[ ${#scenarios[@]} -gt 0 ] || scenarios=(runs_shell runs_programs sets_size draws_cells sends_keys sends_modern_keys composes searches opens_links guards_clipboard reads_settings selects_primary edits_in_vim edits_in_nvim uses_zsh uses_fish works_over_ssh scales_fractionally fills_screen blinks limits_frames logs_frames copies pastes_text takes_drops opens_windows opens_tabs clicks_tabs marks_tabs sizes_hidden_tabs asks_before_closing keeps_no_zombies opens_panes sizes_panes clicks_panes marks_panes points_at_panes draws_panes resizes_panes asks_before_closing_panes leaks_no_panes connects_to_servers adds_servers adds_the_first_server connects_again keeps_lost_connections connects_a_second_time colors_servers points_at_servers draws_the_list fits_the_list works_with_servers leaks_no_servers scrolls_back keeps_bar_at_edge moves_cursor hangs_up title_bar reports_mouse floods zooms stays_idle shows_images images_as_text reads_image_files leaks_nothing leaks_no_tabs leaks_no_images draws resizes keyboard repeats pastes pastes_a_lot pastes_nothing edits scrolls pointer drags scales closes reports_crashes compositor_dies idles paces no_display bad_font without_avx2 leaks)

for tool in sway swaymsg grim wtype wl-copy python3; do
    command -v "$tool" >/dev/null || { echo "SKIPPED: $tool is not installed"; exit 77; }
done

work=$(mktemp -d "${TMPDIR:-/tmp}/baremtty-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

sway_pid='' app_pid='' pointer_pid='' owner_pid=''

# ---- Helpers ----

fail() { echo "  $*" >&2; cat state/baremtty/crash-*.txt >&2 2>/dev/null; exit 1; }

# Polls a command for up to five seconds.
wait_for() {
    for _ in $(seq 100); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.05
    done
    fail "timed out waiting for: $*"
}

# process_ends PID: waits at most five seconds for the end of a process. `tail --pid` would need a file watch, and other
# programs of the user may have taken all of them.
process_ends() {
    for _ in $(seq 250); do
        kill -0 "$1" 2>/dev/null || return 0
        sleep 0.02
    done
    return 1
}

start_sway() {
    export XDG_RUNTIME_DIR=$PWD/runtime
    mkdir -m 700 "$XDG_RUNTIME_DIR"
    export XDG_CONFIG_HOME=$PWD/config XDG_STATE_HOME=$PWD/state # never the files of the user
    unset DISPLAY WAYLAND_DISPLAY SWAYSOCK
    WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
        sway -c "$here/sway.conf" >sway.log 2>&1 &
    sway_pid=$!
    trap 'kill $sway_pid $app_pid $pointer_pid 2>/dev/null; kill -KILL $owner_pid 2>/dev/null; wait 2>/dev/null' EXIT
    SWAYSOCK=$XDG_RUNTIME_DIR/sway-ipc.$(id -u).$sway_pid.sock
    export SWAYSOCK WAYLAND_DISPLAY=wayland-1
    wait_for swaymsg -t get_version
}

window_is_mapped() { swaymsg -t get_tree | grep -q '"app_id": "baremtty"'; }

# start_app [options...]: starts baremtty in the background and waits for its window. A command
# prefix can be given in the variable `wrapper`.
start_app() {
    ${wrapper:-} "$app" --diagnostics "$@" >stdout.log 2>app.log &
    app_pid=$!
    wait_for window_is_mapped
    sleep 0.2 # let the configure events caused by floating the window settle
}

start_demo() { start_app --demo; }

# finish [exit status]: waits for the application, bounded, and checks how it exited.
finish() {
    process_ends "$app_pid" || fail "the application did not exit"
    wait "$app_pid"
    local status=$?
    [ "$status" -eq "${1:-0}" ] || fail "exit status $status instead of ${1:-0}: $(tail -n 5 app.log)"
    app_pid=''
}

# window COMMAND: runs a sway command on the application window.
window() { swaymsg -q "[app_id=\"baremtty\"] $1"; }

reported() { sed -n "s/^$1=//p" app.log; }
expect() { [ "$(reported "$1")" = "$2" ] || fail "$1 is '$(reported "$1")', expected '$2'"; }

# expect_pixel X Y RRGGBB: checks a color at coordinates relative to the initial window position.
expect_pixel() {
    local got
    got=$(grim -t ppm -s 1 -g "$((100 + $1)),$((80 + $2)) 1x1" - | tail -c 3 | od -An -tx1 | tr -d ' \n')
    [ "$got" = "$3" ] || fail "pixel $1,$2 is $got, expected $3"
}

# Attaches a virtual pointer that is controlled through file descriptor 9.
attach_pointer() {
    mkfifo pointer.fifo
    python3 "$here/virtual_pointer.py" 1920 1200 <pointer.fifo &
    pointer_pid=$!
    exec 9>pointer.fifo
    wait_for grep -q 'pointer=true' app.log
}
cursor() { echo "move $((100 + $1)) $((80 + $2))" >&9; sleep 0.1; }
button() { echo "$1" >&9; sleep 0.1; }
scroll() { echo "scroll $1" >&9; sleep 0.1; }

# The virtual keyboard only exists while wtype runs: give the client time to bind it.
type_keys() { wtype -s 300 "$@" -s 100; }
press_paste() { type_keys -M ctrl v -m ctrl; sleep 0.2; }

# expect_cell COLUMN ROW RRGGBB: checks the color in the top left corner of a cell. They are 9x18
# pixels and start 8 pixels from the edges.
expect_cell() { expect_pixel $((9 + 9 * $1)) $((9 + 18 * $2)) "$3"; }
point_at() { cursor $((12 + 9 * $1)) $((17 + 18 * $2)); }
click() { button press; button release; }

expect_file() {
    wait_for test -s "$1"
    sleep 0.1
    [ "$(cat "$1")" = "$2" ] || fail "$1 contains '$(cat -v "$1")', expected '$(cat -v <<<"$2")'"
}

# ---- Scenarios: the terminal ----

# Without a command the shell of the user runs, and the window closes with it.
runs_shell() {
    SHELL=/bin/bash HOME=$PWD start_app
    type_keys 'tty -s && echo $TERM $COLORTERM $0 >env; stty size >size; exit 3' -k Return
    finish
    expect_file env 'xterm-256color truecolor /bin/bash'
    expect_file size "$(reported rows) $(reported columns)"
    expect columns 100
    # A command from the command line passes its status on.
    start_app -e sh -c 'sleep 0.5; exit 3'
    finish 3
}

sets_size() {
    start_app -e sh -c 'trap "stty size >size" WINCH; while :; do sleep 0.02; done'
    window 'resize set 500 400'
    sleep 0.3
    window kill
    finish
    expect columns 52
    expect rows 21
    expect_file size '21 52'
}

draws_cells() {
    # shellcheck disable=SC1003
    start_app -e sh -c 'printf "\033[41m  \033[48;5;21m \033[48;2;1;2;3m \033[7m \033[m█\033[7m \033[m\r\n\n\033]11;#203050\007\033[31m\033[3 q"; read _'
    expect_cell 0 0 e5626b
    expect_cell 1 0 e5626b
    expect_cell 2 0 0000ff
    expect_cell 3 0 010203
    expect_cell 4 0 d7dee8
    expect_cell 5 0 d7dee8
    expect_cell 7 0 203050   # the new background, also in cells drawn before
    expect_pixel 2 2 203050  # and in the margin
    expect_pixel 10 43 203050
    expect_pixel 8 44 4fc3f7 # without focus the cursor is an outline
    window kill
    finish
}

sends_keys() {
    start_app -e sh -c 'stty raw -echo; printf "\033[?1h"; head -c 31 >keys'
    type_keys 'aż' -k Up -k Return -k BackSpace -k F5 -k Tab -M ctrl c -k Left -m ctrl -M alt x -m alt -k Delete -M shift -k Tab -m shift -k Escape
    finish
    expect_file keys "$(printf 'a\305\274\033OA\r\177\033[15~\t\003\033[1;5D\033x\033[3~\033[Z\033')"
}

# type_on LAYOUT LINE...: types on a virtual keyboard with a real layout, see virtual_keyboard.py.
type_on() {
    local layout=$1
    shift
    { echo 'sleep 300'; printf '%s\n' "$@"; echo 'sleep 100'; } | python3 "$here/virtual_keyboard.py" "$layout"
}

# The keyboard protocol of kitty with two layouts. tests/integration/compare_keys.py covers all keys.
# Matches are in the lines 40, 60 and 199 of 200, each in another column. The prompt is in the last row.
searches() {
    start_app -e sh -c 'i=0; while [ $i -lt 200 ]; do case $i in 40) echo "Needle";; 60) echo "$i a Needle";; 199) echo "$i a Needle";; *) echo "$i";; esac; i=$((i+1)); done; head -n 1 >typed'
    local match=2f4c6e bar=3b4656 empty=10141a
    type_keys -M ctrl -M shift f -m shift -m ctrl
    expect_cell 1 29 "$bar"
    type_keys needlex
    expect_cell 6 28 "$empty"
    type_keys -k BackSpace
    expect_cell 6 28 "$match"
    type_keys -M ctrl -M shift c -m shift -m ctrl
    [ "$(wl-paste -n)" = Needle ] || fail "copied '$(wl-paste -n)'"
    # Matches that were not visible are scrolled to the middle.
    type_keys -k Return
    expect_cell 10 15 "$match"
    type_keys -k Return
    expect_cell 0 15 "$match"
    expect_cell 10 15 "$empty"
    type_keys -M shift -k Return -m shift
    expect_cell 10 15 "$match"
    type_keys -k Escape
    expect_cell 1 29 "$empty"
    type_keys typed -k Return
    finish
    expect_file typed typed
}

# Dead keys and the Compose key. The sequence with → is one of the user's own.
composes() {
    export HOME=$PWD
    printf 'include "%%L"\n<Multi_key> <minus> <greater> : "→"\n<x> <y> : "ж"\n' >.XCompose
    start_app -e sh -c 'stty raw -echo; head -c 14 >keys'
    type_keys -k dead_acute e -k Multi_key -k minus -k greater -k x -k y -k dead_acute -k Escape b -k dead_diaeresis -M ctrl c -m ctrl -k dead_circumflex -k o -M shift -k dead_cedilla -m shift -k c z
    finish
    expect_file keys "$(printf '\303\251\342\206\222\320\266b\003\303\264\303\247z')"
}

sends_modern_keys() {
    start_app -e sh -c 'stty raw -echo; printf "\033[>7u\033[?u"; head -c 79 >keys; printf "\033[<u"; head -c 3 >old'
    type_on us,ru 'tap esc a' 'press leftctrl leftshift' 'tap a' 'release leftshift leftctrl' \
        'layout 1' 'press leftctrl' 'tap c' 'release leftctrl' 'layout 0'
    type_on us 'press leftctrl' 'tap i' 'release leftctrl' 'tap up'
    finish
    # The answer to the question about the flags comes first.
    expect_file keys "$(printf '\033[?7u\033[27u\033[27;1:3ua\033[97;1:3u\033[97:65;6u\033[97:65;6:3u\033[1089::99;5u\033[1089::99;5:3u')"
    expect_file old "$(printf '\t\033[A' | head -c 3)"
}

# The second window needs the settings, which are given with a relative path, and starts where the first one is now.
opens_windows() {
    mkdir 'a b'
    printf '#!/bin/sh\ncd "%s/$1" && shift; pwd >>"%s/where"; exec cat\n' "$PWD" "$PWD" >shell
    chmod +x shell
    printf '[shell]\nprogram = "%s/shell"\narguments = ["a b"]\n' "$PWD" >config.toml
    start_app --config=config.toml --frame-log=frames.csv
    expect_file where "$PWD/a b"
    sed -i 's/^cd .*; pwd/pwd/' shell
    type_keys -M ctrl -M shift n -m shift -m ctrl
    both_started() { [ "$(wc -l <where)" = 2 ]; }
    wait_for both_started
    [ "$(sort -u where | wc -l)" = 1 ] || fail "$(cat where)"
    [ "$(swaymsg -t get_tree | grep -c '"app_id": "baremtty"')" = 2 ] || fail 'there are not two windows'
    # Both read the same keys only if they have the focus: the new one, then the old one.
    type_keys -M ctrl d -m ctrl
    sleep 0.3
    kill -0 "$app_pid" || fail 'the first window has gone with the second'
    type_keys -M ctrl d -m ctrl
    finish
}

# start_tabs [options...]: starts the terminal with a shell that writes its input to the file in.N, where N counts the
# shells, and its directory to dir.N.
start_tabs() {
    printf '#!/bin/sh\nn=$(ls "%s" | grep -c ^dir)\npwd >"%s/dir.$n"; printf "\\033]2;shell $n\\007"\n[ $n = 0 ] && cd /usr\nexec cat >"%s/in.$n"\n' "$PWD" "$PWD" "$PWD" >shell
    chmod +x shell
    start_app --set=shell.program="$PWD/shell" "$@"
    expect_file dir.0 "$PWD"
}
new_tab() { type_keys -M ctrl -M shift t -m shift -m ctrl; sleep 0.2; }
title() { swaymsg -t get_tree | grep -qF "\"name\": \"${1//\//\\\/}\"" || fail "the title is not '$1'"; }

opens_tabs() {
    start_tabs
    type_keys a -k Return
    new_tab
    expect_file dir.1 /usr # where the first one has gone in the meantime
    title 'shell 1'
    type_keys b -k Return
    new_tab
    type_keys c -k Return -M ctrl -k Tab -m ctrl # from the last to the first
    title 'shell 0'
    type_keys 1 -k Return -M ctrl -M shift -k Tab -m shift -m ctrl 3 -k Return -M ctrl -k Prior -m ctrl 2 -k Return
    type_keys -M alt 1 -m alt 1 -k Return -M alt 3 -m alt 3 -k Return -M alt 9 -m alt 3 -k Return
    # The third one goes to the left, so the first one is in the middle.
    type_keys -M ctrl -M shift -k Prior -m shift -m ctrl -M alt 3 -m alt 2 -k Return -M alt 2 -m alt 3 -k Return
    sleep 0.2
    expect_file in.0 "$(printf 'a\n1\n1')"
    expect_file in.1 "$(printf 'b\n2\n2')"
    expect_file in.2 "$(printf 'c\n3\n3\n3\n3')"
    type_keys -M ctrl d -m ctrl # the next one takes its place
    title 'shell 1'
    type_keys -M ctrl d -m ctrl
    title 'shell 0'
    # A single one leaves the keys to the program.
    type_keys -M alt 1 -m alt -k Return
    expect_file in.0 "$(printf 'a\n1\n1\n\0331')"
    type_keys -M ctrl d -m ctrl
    finish
    expect tabs 1
}

clicks_tabs() {
    start_tabs --title-bar
    attach_pointer
    cursor 20 17 # the button with the plus
    click
    wait_for test -s dir.1
    # Tabs of 220 pixels, and then the button again.
    expect_pixel 100 25 1a2029
    expect_pixel 300 25 10141a
    cursor 460 17
    click
    wait_for test -s dir.2
    sleep 0.1
    title 'shell 2'
    cursor 100 17
    click
    title 'shell 0'
    expect_pixel 100 25 10141a
    expect_pixel 300 25 1a2029
    # Dragged behind the others.
    button press
    cursor 300 17
    cursor 600 17
    button release
    expect_pixel 600 25 10141a
    title 'shell 0'
    scroll -1
    title 'shell 2'
    scroll 1
    title 'shell 0'
    type_keys x -k Return
    expect_file in.0 x
    # The shell waits in `cat`, so the first click only asks.
    cursor 207 17
    expect_pixel 200 10 c94f4f # around the cross under the pointer
    click
    click
    sleep 0.2
    title 'shell 0'
    cursor 100 17
    for _ in 1 2; do button 'press middle'; button 'release middle'; done
    sleep 0.2
    title 'shell 0'
    expect_pixel 600 5 1a2029 # a single title again
    type_keys y -k Return
    expect_file in.0 "$(printf 'x\ny')"
    window kill
    finish
    expect tabs 1
}

marks_tabs() {
    # Every shell waits until it may go on.
    printf 'go() { while [ ! -e "%s/go.$1" ]; do sleep 0.05; done; }\n' "$PWD" >rc
    HOME=$PWD ENV=$PWD/rc start_app --set=shell.program=/bin/sh
    title baremTTY
    new_tab
    type_keys 'cd /usr/share; go 2; seq 3' -k Return
    new_tab
    type_keys 'cd /; go 3; printf \\a' -k Return
    new_tab
    type_keys 'go 4; while sleep 0.1; do echo; done' -k Return -M alt 1 -m alt
    # The marks are 13 pixels from the ends of tabs of 220 pixels.
    for x in 427 647 867; do expect_pixel "$x" 17 1a2029 && expect_pixel $((x - 4)) 17 1a2029; done
    touch go.2 go.3 go.4
    sleep 0.5
    for x in 427 867; do expect_pixel "$x" 17 1a2029 && expect_pixel $((x - 4)) 17 9aa6b6; done # a ring: they work
    expect_pixel 647 17 e5b454
    sleep 3
    expect_pixel 427 17 4fa3e0
    expect_pixel 647 17 e5b454
    expect_pixel 863 17 9aa6b6
    title '~'
    type_keys -M alt 2 -m alt
    title share
    type_keys -M alt 3 -m alt
    title /
    type_keys 'sleep 100' -k Return
    sleep 0.3
    title 'sleep · /'
    type_keys -M alt 1 -m alt
    expect_pixel 427 17 1a2029
    expect_pixel 647 17 1a2029
    window kill
    sleep 0.2
    window kill # programs run, so the first time only asks
    finish
}

# Hidden terminals keep their size until they are shown.
sizes_hidden_tabs() {
    # There is also a signal when only the size in pixels changes.
    printf '#!/bin/sh\nsize() { new=$(stty size); [ "$new" = "$old" ] || echo "$new" >>"$0.$$"; old=$new; }\ntrap size WINCH; size; while :; do sleep 0.05; done\n' >size
    chmod +x size
    start_app --set=shell.program="$PWD/size"
    wait_for test -n "$(ls size.*)"
    local first second
    first=$(ls size.*)
    expect_file "$first" '30 100'
    new_tab
    for second in size.*; do [ "$second" = "$first" ] || break; done
    expect_file "$second" '28 100' # it never had another one
    window 'resize set 500 400'
    sleep 0.3
    expect_file "$first" '30 100'
    expect_file "$second" "$(printf '28 100\n19 52')"
    type_keys -M alt 1 -m alt
    sleep 0.2
    expect_file "$first" "$(printf '30 100\n19 52')"
    window kill
    finish
}

asks_before_closing() {
    # What runs notices that it is closed.
    cat >shell <<END
#!/bin/sh
cd "$PWD"
set -m
sh -c 'trap "echo ended >>ended; exit" HUP; echo started >>started; while :; do sleep 0.05; done'
END
    chmod +x shell
    started() { [ "$(wc -l <started)" = "$1" ]; }
    ended() { [ "$(wc -l <ended)" = "$1" ]; }
    start_app --set=shell.program="$PWD/shell"
    new_tab
    new_tab
    wait_for started 3
    type_keys -M ctrl -M shift w -m shift -m ctrl
    sleep 0.2
    [ ! -e ended ] || fail 'the first time ended it'
    expect_pixel 9 530 3b4656 # the question in the last row
    type_keys a # is another answer
    expect_pixel 9 530 10141a
    type_keys -M ctrl -M shift w -m shift -m ctrl
    sleep 0.2
    [ ! -e ended ] || fail 'the question was forgotten'
    type_keys -M ctrl -M shift w -m shift -m ctrl
    wait_for ended 1
    window kill
    sleep 0.3
    kill -0 "$app_pid" || fail 'the window was closed at once'
    window kill
    finish
    wait_for ended 3
}

# Programs may take their time to end, also after their tab is gone.
keeps_no_zombies() {
    printf '#!/bin/sh\ntrap "sleep 0.7; exit" HUP; while :; do sleep 0.05; done\n' >slow
    chmod +x slow
    start_app --set=shell.program="$PWD/slow"
    children() { [ "$(wc -w <"/proc/$app_pid/task/$app_pid/children")" = "$1" ]; }
    for _ in 1 2 3; do new_tab; done
    wait_for children 4
    for _ in 1 2 3; do type_keys -M ctrl -M shift w -m shift -m ctrl; done
    wait_for children 1
    open_files() { find "/proc/$app_pid/fd" -type l | wc -l; }
    descriptors=$(open_files)
    new_tab
    type_keys -M ctrl -M shift w -m shift -m ctrl
    wait_for children 1
    [ "$(open_files)" = "$descriptors" ] || fail 'descriptors stay open'
    window kill
    finish
}

# drag TYPE DATA...: drags something into the terminal from a window that lies below it.
drag() {
    python3 "$here/drag_source.py" "$@" >source.log 2>&1 &
    local source=$!
    wait_for grep -q ready source.log
    sleep 0.2
    cursor -60 -40
    button press
    cursor 100 100
    wait_for grep -qE '^(accepted|refused)' source.log
    sleep 0.1
    button release
    process_ends "$source" || { kill "$source"; echo 'nothing happened' >>source.log; }
}

takes_drops() {
    start_app -e sh -c 'stty raw -echo; printf "\033[?2004h"; head -c 85 >dropped'
    attach_pointer
    drag text/plain /tmp/no text/uri-list $'file:///tmp/a%20b;%27.txt\r\nfile:///x%0Areboot\r\n'
    [ "$(tail -n 2 source.log)" = $'sent text/uri-list\nfinished' ] || fail "$(cat source.log)"
    drag image/png x
    [ "$(tail -n 1 source.log)" = cancelled ] || fail "$(cat source.log)"
    drag 'text/plain;charset=utf-8' größe
    [ "$(tail -n 1 source.log)" = finished ] || fail "$(cat source.log)"
    drag text/uri-list 'https://example.org/?a'
    finish
    expect_file dropped "$(printf "\033[200~/tmp/a\\\\ b\\\\;\\\\'.txt \033[201~\033[200~größe\033[201~\033[200~https://example.org/\\\\?a \033[201~")"
    grep -q '1 dropped files were left out' app.log || fail 'no warning about the name with a line break'
}

# Typing, mouse, pasting and special keys in an editor. The text begins in the first cell.
edits_in() {
    command -v "$1" >/dev/null || { echo "  $1 is not installed" >&2; exit 77; }
    export HOME=$PWD
    seq -f 'line %g' 60 >text
    printf 'pasted 1\n\tpasted 2' | wl-copy
    start_app -e "$1" -u NONE -i NONE -c 'set nocp mouse=a noswapfile' -c 'nnoremap <C-Right> A right<Esc>' "${@:2}" text
    sleep 0.3
    type_keys 'ié世 ' -k Escape
    attach_pointer
    point_at 3 4
    click
    sleep 0.1
    type_keys 'x' -M ctrl -k Right -m ctrl -M shift -k F5 -m shift -k Down 'S' -M ctrl -M shift v -m shift -m ctrl
    sleep 0.3
    type_keys -k Escape
    scroll 5
    sleep 0.2
    point_at 0 0
    click
    sleep 0.1
}

edits_in_vim() {
    # Where Neovim is installed too, `vim` may start that.
    edits_in "$(command -v vim.basic || echo vim)" -c 'nnoremap <S-F5> A F5<Esc>'
    type_keys 'D:wq' -k Return
    finish
    [ "$(head -n 7 text)" = "$(printf 'é世 line 1\nline 2\nline 3\nline 4\nlin 5 right F5\npasted 1\n\tpasted 2')" ] || fail "$(head -n 8 text | cat -A)"
    [ "$(grep -c '^$' text)" = 1 ] || fail 'the wheel and a click did not get to a later line'
}

# It can tell Ctrl+I from Tab only with the keyboard protocol. Shift+F5 is F17 in the terminfo entry of xterm.
edits_in_nvim() {
    edits_in nvim -c 'nnoremap <F17> A F5<Esc>' -c 'nnoremap <Tab> A tab<Esc>' -c 'nnoremap <C-i> A ctrl-i<Esc>'
    type_keys 'D' -k Tab -M ctrl i -m ctrl ':wq' -k Return
    finish
    [ "$(head -n 7 text)" = "$(printf 'é世 line 1\nline 2\nline 3\nline 4\nlin 5 right F5\npasted 1\n\tpasted 2')" ] || fail "$(head -n 8 text | cat -A)"
    [ "$(grep -c '^ tab ctrl-i$' text)" = 1 ] || fail "$(grep -n tab text | cat -A)"
}

# Keys for editing a command, in the middle of characters of different widths. Zsh binds neither Home nor End.
uses_shell() {
    command -v "$1" >/dev/null || { echo "  $1 is not installed" >&2; exit 77; }
    export HOME=$PWD
    start_app -e "$@"
    sleep 0.5
    type_keys 'echo größe 世界 end >resul' -M ctrl ad -m ctrl 'e' -M ctrl e -m ctrl 't' -k Left -k Left -k Right -k Return
    expect_file result 'größe 世界 end'
    type_keys 'echo again >second' -k Return
    expect_file second again
    type_keys -k Up -k Up -k BackSpace -k BackSpace -k BackSpace -k BackSpace -k BackSpace -k BackSpace 'third' -k Return
    expect_file third 'größe 世界 end'
    type_keys 'sleep 100' -k Return
    sleep 0.2
    type_keys -M ctrl c -m ctrl
    sleep 0.1
    type_keys 'exit 3' -k Return
    finish 3
}

uses_zsh() { uses_shell zsh -f; }
uses_fish() { uses_shell fish --no-config; }

# A server for this connection only, with keys of its own. Neither side reads the files of the user or asks an agent.
works_over_ssh() {
    local server=/usr/sbin/sshd
    [ -x "$server" ] || { echo '  sshd is not installed' >&2; exit 77; }
    ssh-keygen -q -t ed25519 -N '' -f host || fail 'cannot make a key'
    ssh-keygen -q -t ed25519 -N '' -f key || fail 'cannot make a key'
    echo "server $(cat host.pub)" >known
    printf '%s\n' "HostKey $PWD/host" "AuthorizedKeysFile $PWD/key.pub" "SetEnv HOME=$PWD" 'StrictModes no' 'UsePAM no' 'PasswordAuthentication no' \
        'KbdInteractiveAuthentication no' 'PermitUserRC no' 'PidFile none' >sshd_config
    cat >remote.sh <<'EOF'
trap 'stty size >resized' WINCH
stty size >size
echo $TERM >term
read -r line
echo "$line" >typed
printf '\033[2J\033[H\033_Ga=T,f=24,s=1,v=1,c=2,r=1,q=2;/wAA\033\134'
until [ -s resized ]; do sleep 0.1; done
exit 4
EOF
    start_app -e ssh -t -F none -i key -o IdentityAgent=none -o IdentitiesOnly=yes -o UserKnownHostsFile="$PWD/known" -o GlobalKnownHostsFile=/dev/null \
        -o StrictHostKeyChecking=yes -o ProxyCommand="$server -i -f $PWD/sshd_config -E $PWD/sshd.log" "$(id -un)@server" \
        "cd '$PWD' && exec bash --norc remote.sh"
    expect_file size '30 100'
    expect_file term xterm-256color
    # The line is edited by the kernel of the other side, which has to know that the text is UTF-8.
    type_keys 'größ世' -k BackSpace 'e' -k Return
    expect_file typed größe
    expect_cell 0 0 ff0000
    window 'resize set 500 400'
    expect_file resized '21 52'
    finish 4
}

# Only a click together with Ctrl opens a link, and only if a browser is meant to handle it.
opens_links() {
    mkdir bin
    printf '#!/bin/sh\nprintf "%%s|" "$@" >>%s/opened\n' "$PWD" >bin/xdg-open
    chmod +x bin/xdg-open
    PATH=$PWD/bin:$PATH start_app -e sh -c 'printf "\033]8;;https://example.org/?a=\$(x)&b\007link\033]8;;\007 \033]8;;file:///bin/sh\007file\033]8;;\007"; read _'
    attach_pointer
    python3 "$here/virtual_keyboard.py" us 2>/dev/null 8>&- < <(sleep 0.5; echo 'press leftctrl'; sleep 1.5; echo 'release leftctrl'; sleep 0.8) &
    point_at 1 0
    click # without Ctrl
    [ ! -e opened ] || fail 'a plain click has opened a link'
    sleep 0.6
    cursor 13 18
    expect_pixel 20 $((8 + 18 * 29 + 1)) 3b4656 # the address is shown in the last row
    click
    wait_for test -s opened
    point_at 6 0
    click
    sleep 0.2
    window kill
    finish
    [ "$(cat opened)" = 'https://example.org/?a=$(x)&b|' ] || fail "opened '$(cat opened)'"
    grep -q 'links of this kind are not opened' app.log || fail 'nothing was said about the other link'
}

# Without permission, a program can neither write nor read the clipboard.
guards_clipboard() {
    printf 'secret' | wl-copy
    start_app -e sh -c 'stty raw -echo; printf "\033]52;c;aGVsbG8=\007\033]52;c;?\007\033[6n"; head -c 6 >answer; sleep 1'
    finish
    expect_file answer "$(printf '\033[1;1R')"
    [ "$(wl-paste -n)" = secret ] || fail "the clipboard contains '$(wl-paste -n)'"
}

# Settings are used, and a mistake is shown in the window instead of keeping it from opening.
reads_settings() {
    mkdir -p "$XDG_CONFIG_HOME/baremtty"
    cat >"$XDG_CONFIG_HOME/baremtty/config.toml" <<'END'
[window]
columns = 60
rows = 12
padding = 20
[colors]
background = "#102030"
[shell]
program = "/bin/sh"
arguments = ["-c", "echo $TERM >term; stty size >size; printf '\\033[41m \\033[m'; read _"]
term = "xterm-baremtty"
[font]
size = "big"
END
    start_app
    expect_pixel 5 5 102030
    # Below the message, whose length depends on the path.
    local row found=''
    for row in 2 3 4 5 6 7; do
        [ "$(grim -t ppm -s 1 -g "121,$((101 + 18 * row)) 1x1" - | tail -c 3 | od -An -tx1 | tr -d ' \n')" = e5626b ] && found=$row
    done
    [ -n "$found" ] || fail 'the output of the shell is missing'
    window kill
    finish
    expect_file term xterm-baremtty
    expect_file size '12 60'
    grep -q 'config.toml:12: font.size: expected a number' app.log || fail 'the mistake was not reported'

    "$app" --check-config >checked && fail '--check-config has not noticed the mistake'
    grep -q ':12: font.size' checked || fail "--check-config says '$(cat checked)'"
    XDG_CONFIG_HOME=/nonexistent "$app" --check-config | grep -q 'no such file' || fail '--check-config does not notice that there is no file'
    start_app --no-config --set=window.columns=70 -e sh -c 'stty size >size2; read _'
    window kill
    finish
    expect_file size2 '30 70'
}

# Selecting is enough to copy, the middle button pastes. The clipboard is not involved.
selects_primary() {
    printf 'clipboard' | wl-copy
    start_app -e sh -c 'echo "one two"; stty -echo; read line; echo "$line" >pasted; read _'
    attach_pointer
    wtype -s 2500 -k Shift_L -s 100 & # keeps the keyboard and with it the focus
    local keyboard=$!
    sleep 0.6
    point_at 4 0
    button press
    point_at 8 0
    button release
    sleep 0.2
    [ "$(wl-paste -n --primary)" = two ] || fail "selected '$(wl-paste -n --primary)'"
    [ "$(wl-paste -n)" = clipboard ] || fail 'the clipboard was changed'
    button 'press middle'
    button 'release middle'
    wait "$keyboard"
    type_keys -k Return
    expect_file pasted two
    window kill
    finish
}

# At 125% and 150% the picture has the pixels of the screen, and the pointer hits the right cell.
scales_fractionally() {
    swaymsg -q 'output HEADLESS-1 scale 1.25'
    start_app -e sh -c 'printf "\033]52;c;aA==\007\033[14t\033[16t"; printf "\r\033[2J\033[H\033[41m \033[m\r\nab"; sleep 0.5; stty size >size; read _'
    attach_pointer
    grim -t ppm -o HEADLESS-1 full.ppm
    # Cells of 11 x 23 pixels, 10 from the edge of the window at 125,100.
    python3 - <<'END' || fail 'the first cell is not where it should be'
import re
data = open("full.ppm", "rb").read()
header = re.match(rb"P6\s(\d+) (\d+)\s255\s", data)
width = int(header[1])
def pixel(x, y): return data[header.end() + 3 * (y * width + x):][:3].hex()
edge = [pixel(134, 115), pixel(135, 115), pixel(145, 115), pixel(146, 115), pixel(140, 109), pixel(140, 110), pixel(140, 132), pixel(140, 133)]
assert edge == ["10141a", "e5626b", "e5626b", "10141a"] * 2, edge
END
    # The second cell of the second row is at 121,114 in logical coordinates. The pointer counts pixels.
    cursor 51 62
    click
    click
    type_keys -M ctrl -M shift c -m shift -m ctrl
    [ "$(wl-paste -n)" = ab ] || fail "copied '$(wl-paste -n)'"
    swaymsg -q 'output HEADLESS-1 scale 1.5'
    sleep 0.3
    window kill
    finish
    expect scale 1.5
    expect_file size '30 100'
}

fills_screen() {
    start_app --title-bar -e sh -c 'read _'
    expect_pixel 5 5 1a2029
    type_keys -M ctrl -M shift -k F11 -m shift -m ctrl
    sleep 0.2
    window 'fullscreen enable' # sway only grants the request to a focused window
    sleep 0.2
    expect_pixel -100 -80 10141a # no title bar in the corner of the screen
    type_keys -M ctrl -M shift -k F11 -m shift -m ctrl
    sleep 0.2
    window kill
    finish
    [ "$(reported resizes)" -ge 2 ] || fail 'the size of the window has not changed'
}

shows_text() {
    grim -t ppm -s 1 -g '110,120 700x400' - >screen.ppm
    [ "$(tail -c 840000 screen.ppm | od -An -v -tx1 -w3 | sort -u | wc -l)" -gt 5 ]
}

# Programs start in the real window, react to a key and leave with a good status.
runs_programs() {
    export HOME=$PWD
    local program key
    while read -r key program; do
        command -v "${program%% *}" >/dev/null || continue
        # Small images of a system have the program, but no pages.
        [ "$program" != 'man true' ] || [ -e "$(man -w true 2>/dev/null)" ] || continue
        # shellcheck disable=SC2086  # the words of the command
        start_app -e $program
        wait_for shows_text
        sleep 0.3
        type_keys "$key"
        finish
    done <<'END'
q less /etc/os-release
q man true
q htop
q top
q btop
END
}

# The cursor blinks while the window has the focus, and rests after a while.
blinks() {
    start_app --set=cursor.blink=true -e sh -c 'read _'
    wtype -s 4000 -k Shift_L &
    sleep 0.4
    local seen=''
    for _ in $(seq 24); do
        seen+=$(grim -t ppm -s 1 -g "110,90 1x1" - | tail -c 3 | od -An -tx1 | tr -d ' \n')' '
        sleep 0.08
    done
    [[ $seen == *4fc3f7*10141a*4fc3f7* ]] || fail "the cursor was: $seen"
    window kill
    finish
}

limits_frames() {
    start_app --set=renderer.frame_limit=20 --frame-log=frames.csv -e sh -c 'while :; do echo; sleep 0.002; done'
    sleep 1.5
    window kill
    finish
    python3 - <<'END' || fail 'the frames do not respect the limit'
import csv
drawn = [int(row["drawing"]) for row in csv.DictReader(open("frames.csv"))][4:]
rate = (len(drawn) - 1) / (drawn[-1] - drawn[0]) * 1e9
assert 15 <= rate <= 20.5, rate
END
}

# The log connects a key with the frame that shows its effect and the time it was presented.
logs_frames() {
    start_app --frame-log=frames.csv -e cat
    type_keys -d 60 abcdefgh
    window kill
    finish
    python3 - <<'END' || fail "the log is wrong: $(head -n 5 frames.csv)"
import csv
frames = [{k: int(v) for k, v in row.items()} for row in csv.DictReader(open("frames.csv"))]
answers = [f for f in frames if f["received"]]
assert 6 <= len(answers) <= 8, len(answers)
for f in answers:
    stages = [f[k] for k in ("received", "written", "answered", "interpreted", "drawing", "drawn", "committed")]
    assert stages == sorted(stages) and all(stages), f
    assert f["callback"] > f["drawn"] or not f["callback"], f
    assert f["presented"] > f["drawn"] or not f["presented"], f
assert sum(f["presented"] != 0 for f in frames) >= len(frames) - 2
END
}

copies() {
    start_app -e sh -c 'echo "first line  "; echo "second, /usr/bin/env x"; read _'
    attach_pointer
    point_at 6 0
    button press
    point_at 5 1
    expect_cell 9 0 2f4c6e
    button release
    type_keys -M ctrl -M shift c -m shift -m ctrl
    [ "$(wl-paste -n)" = "$(printf 'line\nsecond')" ] || fail "copied '$(wl-paste -n)'"
    point_at 12 1
    sleep 0.5 # not a double click together with the one before
    click
    click
    type_keys -M ctrl -M shift c -m shift -m ctrl
    [ "$(wl-paste -n)" = /usr/bin/env ] || fail "copied '$(wl-paste -n)'"
    # Pasting the own selection involves both directions at once.
    type_keys -M ctrl -M shift v -m shift -m ctrl
    expect_cell 9 1 2f4c6e
    window kill
    finish
}

pastes_text() {
    start_app -e sh -c 'stty -echo; cat >pasted; stty raw; printf "\033[?2004h"; head -c 19 >bracketed'
    seq 5000 | wl-copy
    type_keys -M ctrl -M shift v -m shift -m ctrl
    sleep 0.5
    type_keys -M ctrl d -m ctrl
    sleep 0.3
    printf 'a\033[201~\nb' | wl-copy --type 'text/plain;charset=utf-8'
    type_keys -M shift -k Insert -m shift
    finish
    expect_file pasted "$(seq 5000)"
    expect_file bracketed "$(printf '\033[200~a[201~\rb\033[201~' | head -c 19)"
}

# The bar moves with the right edge, also if the thumb keeps its height.
keeps_bar_at_edge() {
    start_app -e sh -c 'seq 200; printf "\033[?25l"; read _'
    expect_pixel 918 545 3b4656
    local width
    for width in 700 1100; do
        window "resize set $width 556"
        window 'move position 100 80'
        sleep 0.3
        expect_pixel $((width - 5)) 545 3b4656
        expect_pixel $((width - 14)) 545 10141a
    done
    expect_pixel 694 545 10141a
    window kill
    finish
}

scrolls_back() {
    start_app -e sh -c 'printf "\033[42m \033[m\r\n"; seq 198; printf "\033[41m \033[m"; read _'
    attach_pointer
    expect_cell 0 0 10141a
    expect_cell 0 29 e5626b
    type_keys -M shift -k Home -m shift
    expect_cell 0 0 81c784
    cursor 300 300
    scroll 1
    expect_cell 0 0 10141a
    scroll -1
    expect_cell 0 0 81c784
    cursor 917 10 # the thumb is at the top: drag it down
    button press
    cursor 917 580
    button release
    expect_cell 0 29 e5626b
    type_keys -M shift -k Home -m shift
    expect_cell 0 0 81c784
    type_keys x # input goes to the end
    expect_cell 0 29 e5626b
    window kill
    finish
    expect history 170
}

# A click moves the cursor of the shell, a word is deleted with the usual key.
moves_cursor() {
    SHELL=/bin/bash HOME=$PWD PS1='$ ' start_app -e bash --norc --noprofile
    attach_pointer
    type_keys 'echo hllo wrong world >out'
    point_at 8 0
    # Hold the keyboard for the time of the click, so that the window has the focus.
    wtype -s 1200 -k Shift_L -s 300 &
    sleep 0.9
    click
    wait $!
    type_keys e -M ctrl -k Right -k Right -m ctrl -M ctrl w -m ctrl -k BackSpace -k Return
    expect_file out 'hello world'
    type_keys 'exit' -k Return
    finish
}

hangs_up() {
    start_app -e bash -c 'trap "echo hup >signal; exit" HUP; while :; do sleep 0.02; done'
    window kill
    finish
    expect_file signal hup
    start_app -e /does/not/exist 2>/dev/null &
    wait_for grep -q 'cannot start the program: /does/not/exist' app.log
}

title_bar() {
    start_app --title-bar -e sh -c 'printf "\033]2;My title\007"; read _'
    swaymsg -t get_tree | grep -q '"name": "My title"' || fail "the title was not set"
    expect_pixel 5 5 1a2029
    attach_pointer
    cursor 904 17
    expect_pixel 890 5 c94f4f # the close button under the pointer
    cursor 300 17
    expect_pixel 890 5 1a2029
    button press # drag the window by 40,30
    cursor 340 47
    button release
    expect_pixel 45 32 1a2029
    window 'move position 100 80'
    cursor 904 17
    click
    finish
}

reports_mouse() {
    start_app -e sh -c 'stty raw -echo; printf "\033[?1000h\033[?1006h"; head -c 28 >mouse'
    attach_pointer
    point_at 4 2
    click
    scroll 1
    finish
    expect_file mouse "$(printf '\033[<0;5;3M\033[<0;5;3m\033[<65;5;3M')"
}

# Much output in a short time, with the window still taking part in everything else.
floods() {
    start_app -e sh -c 'seq 3000000; echo done >finished; printf "\033[41m \033[m"; read _'
    window 'resize set 500 400'
    wait_for test -s finished
    window 'move position 100 80'
    sleep 0.3
    expect_cell 0 20 e5626b
    window kill
    finish
    expect history 10000
    expect bytes_read "$(($(seq 3000000 | wc -c) + 3000000 + 9))"
}

zooms() {
    start_app -e sh -c 'read _'
    type_keys -M ctrl '+' '+' '+' -m ctrl
    window kill
    finish
    expect columns 81
}

stays_idle() { check_idle -e sh -c 'read _'; }

leaks_nothing() {
    command -v valgrind >/dev/null || { echo "  valgrind is not installed" >&2; exit 77; }
    wrapper="valgrind --quiet --error-exitcode=99 --leak-check=full --errors-for-leak-kinds=definite"
    start_app -e sh -c 'printf "\033[1mb\033[3mi\033[m 世界 ─┼ \r\n"; seq 500; cat'
    type_keys 'abc' -k Return -M shift -k Page_Up -m shift
    window 'resize set 500 400'
    attach_pointer
    point_at 0 3
    button press
    point_at 9 9
    button release
    type_keys -M ctrl -M shift c v -m shift -m ctrl
    window 'move position 100 80' # resizing has moved it
    drag image/png x
    drag text/uri-list file:///a text/plain b
    grep -q finished source.log || fail 'nothing was dropped'
    window kill
    finish
}

# One tab ends on its own, one is closed, and one with an open search is left for the end.
leaks_no_tabs() {
    command -v valgrind >/dev/null || { echo "  valgrind is not installed" >&2; exit 77; }
    printf '#!/bin/sh\nseq 300; printf "\\033]2;t\\a"; read _\n' >shell
    chmod +x shell
    wrapper="valgrind --quiet --error-exitcode=99 --leak-check=full --errors-for-leak-kinds=definite"
    start_app --title-bar --set=shell.program="$PWD/shell"
    for _ in 1 2 3; do new_tab; sleep 0.5; done
    type_keys -M ctrl d -m ctrl
    sleep 0.3
    type_keys -M ctrl -M shift w -m shift -m ctrl
    sleep 0.3
    type_keys -M ctrl -M shift f -m shift -m ctrl 29
    type_keys -M alt 1 -m alt
    sleep 0.3
    window kill
    finish
    expect tabs 2
}

# pane KEYSYM: Ctrl+Shift with it. The panes of a window of 100 columns and 30 rows begin at the pixels 0 and 463, and
# after a line and a mark of 2 pixels their cells 8 pixels further.
pane() { type_keys -M ctrl -M shift "$@" -m shift -m ctrl; sleep 0.2; }

opens_panes() {
    start_tabs
    type_keys a -k Return
    pane o
    expect_file dir.1 /usr # where the first one has gone in the meantime
    title 'shell 1'
    type_keys b -k Return
    pane e
    title 'shell 2'
    type_keys c -k Return
    # The shells 0 | 1 above 2. The middle of the first one is at the line between the others.
    pane -k Right
    type_keys 2 -k Return
    pane -k Left
    type_keys 0 -k Return
    pane -k Right
    type_keys 1 -k Return
    pane -k Down
    type_keys 2 -k Return
    pane -k Up
    type_keys 1 -k Return
    pane -k Left
    pane -k Up
    type_keys 0 -k Return
    pane -k Return # without the others
    title 'shell 0 (+2)'
    pane -k Down # there is nothing below it
    title 'shell 0 (+2)'
    pane -k Right
    title 'shell 1'
    pane -k Return
    title 'shell 1 (+2)'
    pane -k Return
    title 'shell 1'
    expect_file in.0 "$(printf 'a\n0\n0')"
    expect_file in.1 "$(printf 'b\n1\n1')"
    expect_file in.2 "$(printf 'c\n2\n2')"
    new_tab # hides all of them
    title 'shell 3'
    type_keys d -k Return -M alt 1 -m alt
    title 'shell 1'
    type_keys -M ctrl d -m ctrl # the one below takes its room
    title 'shell 2'
    type_keys -M ctrl d -m ctrl
    title 'shell 0'
    # A single one leaves the keys to the program.
    pane -k Right
    type_keys -M alt -M shift -k Left -m shift -m alt -k Return
    expect_file in.0 "$(printf 'a\n0\n0\n\033[1;6C\033[1;4D')"
    type_keys -M ctrl d -m ctrl
    sleep 0.2
    type_keys -M ctrl d -m ctrl
    finish
    expect_file in.3 d
    expect tabs 1
    expect panes 1
}

# Every program learns its size, before it starts and later, and never one that is not true.
sizes_panes() {
    printf '#!/bin/sh\nn=$(ls "%s" | grep -c ^size)\nsize() { new=$(stty size); [ "$new" = "$old" ] || echo "$new" >>"%s/size.$n"; old=$new; }\ntrap size WINCH; size; while :; do sleep 0.02; done\n' "$PWD" "$PWD" >shell
    chmod +x shell
    start_app --set=shell.program="$PWD/shell"
    expect_file size.0 '30 100'
    pane o
    # Columns: (924 - 1) / 2 pixels without margins and the scroll bar.
    expect_file size.0 "$(printf '30 100\n29 48')"
    expect_file size.1 '29 48'
    pane e
    expect_file size.1 "$(printf '29 48\n14 48')"
    expect_file size.2 '14 48'
    type_keys -M alt -M shift -k Left -k Left -k Up -m shift -m alt
    sleep 0.2
    [ "$(tail -n 1 size.0)" = '29 44' ] || fail "$(cat size.0)"
    [ "$(tail -n 1 size.1)" = '13 52' ] || fail "$(cat size.1)"
    [ "$(tail -n 1 size.2)" = '15 52' ] || fail "$(cat size.2)"
    # Every step counts, also of those that come between two frames.
    type_keys -M alt -M shift -k Right -k Right -k Right -k Right -k Right -k Right -k Right -k Right -m shift -m alt
    sleep 0.2
    [ "$(tail -n 1 size.0)" = '29 60' ] || fail "$(cat size.0)"
    type_keys -M alt -M shift -k Left -k Left -k Left -k Left -k Left -k Left -k Left -k Left -m shift -m alt
    sleep 0.2
    [ "$(tail -n 1 size.0)" = '29 44' ] || fail "$(cat size.0)"
    # Hidden ones keep their size.
    pane -k Return
    [ "$(tail -n 1 size.2)" = '29 100' ] || fail "$(cat size.2)"
    [ "$(tail -n 1 size.1)" = '13 52' ] || fail "$(cat size.1)"
    window 'resize set 500 400'
    sleep 0.3
    pane -k Return
    [ "$(tail -n 1 size.0)" = '21 22' ] || fail "$(cat size.0)"
    [ "$(tail -n 1 size.1)" = '9 27' ] || fail "$(cat size.1)"
    [ "$(tail -n 1 size.2)" = '10 27' ] || fail "$(cat size.2)"
    # There is room for two more, but not for a third one.
    for key in o e e e; do pane "$key"; done
    [ -e size.4 ] || fail 'there was room for another pane'
    [ ! -e size.5 ] || fail 'there was no room for another pane'
    window kill
    window kill
    finish
}

clicks_panes() {
    start_tabs
    attach_pointer
    pane o
    pane e
    # Marks at the upper edges, and lines.
    expect_pixel 100 0 2c3644
    expect_pixel 600 0 2c3644
    expect_pixel 461 100 10141a
    expect_pixel 462 100 2c3644
    expect_pixel 600 278 2c3644
    title 'shell 2'
    cursor 100 300
    click
    title 'shell 0'
    type_keys a -k Return
    cursor 600 100
    click
    type_keys b -k Return
    cursor 600 400
    button 'press right'
    button 'release right'
    type_keys c -k Return
    # Dragging the lines, and a double click makes all panes equal.
    cursor 462 200
    button press
    cursor 300 200
    cursor 301 210
    button release
    expect_pixel 301 100 2c3644
    expect_pixel 462 100 10141a
    cursor 600 278
    button press
    cursor 600 5 # there have to be two rows at least
    button release
    expect_pixel 600 54 2c3644
    cursor 301 300
    click
    click
    expect_pixel 462 100 2c3644
    expect_pixel 600 278 2c3644
    title 'shell 2'
    expect_file in.0 a
    expect_file in.1 b
    expect_file in.2 c
    window kill
    finish
}

# The pane that receives the input has a blue mark while the window has the focus.
marks_panes() {
    start_tabs
    pane o
    expect_pixel 100 0 2c3644
    expect_pixel 600 0 2c3644
    mkfifo keyboard.fifo
    python3 "$here/virtual_keyboard.py" us <keyboard.fifo 8>&- &
    exec 7>keyboard.fifo
    held() { printf '%s\n' 'press leftctrl leftshift' "tap $1" 'release leftshift leftctrl' >&7; sleep 0.3; }
    sleep 0.5
    expect_pixel 100 0 2c3644
    expect_pixel 600 0 4fa3e0
    held left
    expect_pixel 100 0 4fa3e0
    expect_pixel 600 0 2c3644
    held enter # alone, over the whole width
    expect_pixel 100 0 4fa3e0
    expect_pixel 600 0 4fa3e0
    held enter
    expect_pixel 600 0 2c3644
    held e
    expect_pixel 100 0 2c3644
    expect_pixel 100 280 4fa3e0
    held w
    expect_pixel 100 0 4fa3e0
    held w # a single pane has no mark
    expect_pixel 100 0 10141a
    exec 7>&-
    window kill
    finish
    expect panes 1
}

# What is dropped or scrolled belongs to the pane below the pointer, a selection to the one where it was begun.
points_at_panes() {
    printf '#!/bin/sh\nn=$(ls "%s" | grep -c ^dir)\n: >"%s/dir.$n"; seq 100 199\nif [ $n = 1 ]; then stty raw -echo; printf "\\033[?1000h\\033[?1006h"; fi; exec cat >"%s/in.$n"\n' "$PWD" "$PWD" "$PWD" >shell
    chmod +x shell
    start_app --set=shell.program="$PWD/shell"
    attach_pointer
    pane o
    pane e
    cursor 100 100
    scroll -1 # the first pane goes back by three lines
    cursor 600 100
    scroll 1
    expect_file in.1 "$(printf '\033[<65;15;6M')"
    # The first of 29 rows, of which the last one is empty, shows the line 169 now.
    cursor 9 24
    button press
    cursor 37 24
    cursor 700 24
    button release
    type_keys -M ctrl -M shift c -m shift -m ctrl
    [ "$(wl-paste -n)" = 169 ] || fail "copied '$(wl-paste -n)'"
    cursor 600 400
    click
    drag text/plain dropped # onto the first one
    type_keys -k Return
    expect_file in.0 dropped
    window kill
    finish
}

# One pane prints without a pause and one never finishes its frame. What the others show is what a new drawing shows.
draws_panes() {
    printf '#!/bin/sh\nn=$(ls "%s" | grep -c ^dir)\n: >"%s/dir.$n"\ncase $n in 1) while [ ! -e "%s/stop" ]; do seq 1000; done; clear;; 2) printf "\\033[?2026h\\033[41mx";; esac\nprintf "\\033[42m$n"; exec cat\n' "$PWD" "$PWD" "$PWD" >shell
    chmod +x shell
    start_app --set=shell.program="$PWD/shell"
    pane o
    pane e
    pane -k Left
    type_keys abc
    expect_pixel 9 12 81c784
    expect_pixel 45 12 10141a
    expect_pixel 472 291 e5626b
    touch stop
    sleep 0.5
    expect_pixel 472 12 81c784
    grim -t ppm partly.ppm
    # Everything is drawn anew after the pane was alone.
    pane -k Return
    pane -k Return
    grim -t ppm anew.ppm
    cmp partly.ppm anew.ppm || fail 'something was not drawn'
    window kill
    finish
}

# Whatever the sizes were in between, the panes return to their places.
resizes_panes() {
    printf '#!/bin/sh\nn=$(ls "%s" | grep -c ^dir)\n: >"%s/dir.$n"; printf "\\033[4$((n + 1))m$n"; exec cat\n' "$PWD" "$PWD" >shell
    chmod +x shell
    start_app --set=shell.program="$PWD/shell"
    pane o
    pane e
    pane o
    window 'resize set 924 556'
    sleep 0.3
    grim -t ppm before.ppm
    window 'resize set 60 40'
    sleep 0.2
    pane -k Return # nothing of this can be seen, but it must not fail
    pane -k Return
    pane e # no room
    window 'resize set 300 1000'
    sleep 0.2
    type_keys -M ctrl -k equal -k equal -k equal -k equal -m ctrl
    swaymsg -q 'output * scale 2'
    sleep 0.3
    pane -k Left
    window 'resize set 700 200'
    sleep 0.2
    swaymsg -q 'output * scale 1'
    type_keys -M ctrl 0 -m ctrl
    window 'resize set 924 556'
    sleep 0.4
    grim -t ppm after.ppm
    cmp before.ppm after.ppm || fail 'the panes have changed'
    [ ! -e dir.4 ] || fail 'there was no room for another pane'
    window kill
    finish
}

asks_before_closing_panes() {
    # The program of the shell keeps running.
    printf '#!/bin/sh\nset -m\nn=$(ls "%s" | grep -c ^dir)\n: >"%s/dir.$n"; printf "\\033]2;shell $n\\007"\nsleep 1000\n' "$PWD" "$PWD" >shell
    chmod +x shell
    start_app --set=shell.program="$PWD/shell"
    pane o
    pane o
    title 'shell 2'
    expect_pixel 9 530 10141a
    pane w
    title 'shell 2'
    expect_pixel 9 530 3b4656 # the question goes over the whole window
    type_keys a
    expect_pixel 9 530 10141a
    pane w
    pane w
    title 'shell 1'
    new_tab
    title 'shell 3'
    # The middle button closes the whole tab, and asks before as well.
    attach_pointer
    cursor 100 17
    button 'press middle'
    button 'release middle'
    sleep 0.2
    title 'shell 3'
    button 'press middle'
    button 'release middle'
    sleep 0.2
    title 'shell 3'
    type_keys -M alt 1 -m alt # is a key for the program, as there is a single tab
    pane o
    window kill
    sleep 0.3
    kill -0 "$app_pid" || fail 'the window was closed at once'
    window kill
    finish
    expect tabs 1
    expect panes 2
}

leaks_no_panes() {
    command -v valgrind >/dev/null || { echo "  valgrind is not installed" >&2; exit 77; }
    printf '#!/bin/sh\nseq 300; printf "\\033]2;t\\a"; read _\n' >shell
    chmod +x shell
    wrapper="valgrind --quiet --error-exitcode=99 --leak-check=full --errors-for-leak-kinds=definite"
    start_app --title-bar --set=shell.program="$PWD/shell"
    for key in o e o; do pane "$key"; sleep 0.5; done
    new_tab
    sleep 0.5
    pane e
    sleep 0.5
    type_keys -M alt 1 -m alt
    pane -k Left
    pane -k Return
    type_keys -M ctrl d -m ctrl
    sleep 0.3
    pane w
    sleep 0.3
    pane f
    window 'resize set 500 400'
    sleep 0.3
    window kill
    finish
    expect tabs 2
    expect panes 4
}

# ---- Scenarios: servers ----

# Makes a home directory with servers, and an `ssh` that connects to nothing. It leaves its arguments in the files call.0, call.1 ...
servers() {
    export HOME=$PWD PATH=$PWD/bin:$PATH
    mkdir -p .ssh bin "$XDG_CONFIG_HOME/baremtty"
    printf '%s\n' 'Host web' '  HostName 203.0.113.7' '  Port 2222' 'Host db web' '  User deploy' 'Host *' '  ServerAliveInterval 30' >.ssh/config
    printf '%s\n' '# mine' '[prod]' 'address = "198.51.100.4"' 'user = "root"' 'color = "#ff0000"' '' '[staging]' 'address = "198.51.100.5"' >"$XDG_CONFIG_HOME/baremtty/servers.toml"
    cat >bin/ssh <<'EOF'
#!/bin/sh
cd "$HOME" || exit
n=$(ls | grep -c ^call)
stty size >"size.$n"
printf '%s\n' "$*" >"call.$n"
printf '\033[4%dm%s\033[m\r\n' $((n + 1)) "$n"
while read -r line; do
    case $line in
        end*) exit "${line#end }" ;;
        kill*) kill "-${line#kill }" $$ ;;
        full) printf '\033[?1049h\033[?1003;1006h\033[45m\033[2Jfull' ;;
        *) echo "$line" >>"typed.$n" ;;
    esac
done
EOF
    chmod +x bin/ssh
}
servers_file() { cat "$XDG_CONFIG_HOME/baremtty/servers.toml"; }
calls() { find . -maxdepth 1 -name 'call.*' | wc -l; }

connects_to_servers() {
    servers
    start_app -e sh -c 'cat >shell.typed'
    pane s
    # Nothing of this is for the shell.
    type_keys 'nothing like this' -k Return
    [ "$(calls)" = 0 ] || fail 'there is no such server'
    type_keys -k Escape
    pane s
    type_keys -k Return
    expect_file call.0 '-l root -- 198.51.100.4'
    expect_file size.0 '27 100'
    pane s # with the server of this tab
    type_keys -k Down -k Down -k Return
    expect_file call.1 '-- web'
    pane s
    type_keys 'STAG'
    pane o
    expect_file call.2 '-- 198.51.100.5'
    pane s
    type_keys 'me@192.0.2.1:22' -k BackSpace -k BackSpace -k BackSpace
    pane e
    expect_file call.3 '-l me -- 192.0.2.1'
    type_keys 'to the last' -k Return
    expect_file typed.3 'to the last'
    [ ! -s shell.typed ] || fail "the shell got '$(cat shell.typed)'"
    [ ! -e typed.0 ] && [ ! -e typed.1 ] && [ ! -e typed.2 ] || fail 'a hidden server has received something'
    type_keys 'end 0' -k Return # a login that ends as it should leaves nothing behind
    type_keys 'to web' -k Return
    expect_file typed.2 'to web'
    window kill
    grep -q 'app_id": "baremtty"' <(swaymsg -t get_tree) || fail 'the window was closed without a question'
    window kill
    finish
    expect panes 4
}

adds_servers() {
    servers
    touch .ssh/work .ssh/work.pub .ssh/lonely.pub
    sha256sum .ssh/config >config.sum
    # A symbolic link into a repository of configuration files stays one.
    mv "$XDG_CONFIG_HOME/baremtty/servers.toml" real.toml
    ln -s "$PWD/real.toml" "$XDG_CONFIG_HOME/baremtty/servers.toml"
    start_app -e sh -c 'cat >shell.typed'
    pane s
    type_keys 'me@192.0.2.9:2200'
    type_keys -M ctrl n -m ctrl
    type_keys 'prod' -k Return # taken
    sleep 0.2
    grep -q 192.0.2.9 real.toml && fail 'two servers have the same name'
    type_keys ' two' -k Tab -k Tab -k Tab -k Tab -k Right -k Tab -k Right -k Right -k Return
    wait_for grep -q 192.0.2.9 real.toml
    expect_file real.toml '# mine
[prod]
address = "198.51.100.4"
user = "root"
color = "#ff0000"

[staging]
address = "198.51.100.5"

["prod two"]
address = "192.0.2.9"
user = "me"
port = 2200
key = "~/.ssh/work"
color = "#e08a3c"'
    [ -L "$XDG_CONFIG_HOME/baremtty/servers.toml" ] || fail 'the symbolic link was replaced'
    # The new one is selected.
    type_keys -k Return
    expect_file call.0 "-p 2200 -l me -i $PWD/.ssh/work -o IdentitiesOnly=yes -- 192.0.2.9"
    # Another name, and no key any more.
    pane s
    type_keys -M ctrl e -m ctrl
    type_keys -k BackSpace -k BackSpace -k BackSpace -k BackSpace 2 -k Tab -k Tab -k Tab -k Tab -k Right -k Return
    wait_for grep -q '^\[prod2\]$' real.toml
    grep -q 'prod two\|^key' real.toml && fail "it was not changed: $(cat real.toml)"
    # The first one is removed, but only if this is asked for twice.
    type_keys -k Home -k Delete -k Down -k Up -k Delete
    sleep 0.2
    grep -q '^\[prod\]$' real.toml || fail 'it was removed without a question'
    type_keys -k Delete
    sleep 0.2
    grep -q '^\[prod\]$' real.toml && fail 'it was not removed'
    # Of what ssh knows, only the color is kept here.
    type_keys web -k Delete -k Delete
    type_keys -M ctrl e -m ctrl
    type_keys -k Right -k Return
    wait_for grep -q '^\[web\]$' real.toml
    expect_file real.toml '# mine
[staging]
address = "198.51.100.5"

[prod2]
address = "192.0.2.9"
user = "me"
port = 2200
color = "#e08a3c"

[web]
color = "#c94f4f"'
    type_keys -k Escape
    sha256sum --quiet -c config.sum || fail 'the configuration of ssh was changed'
    [ ! -s shell.typed ] || fail "the shell got '$(cat shell.typed)'"
    window kill
    window kill
    finish
}

# Without a file there is one after the first server was added, which only the user can read.
adds_the_first_server() {
    servers
    rm -r .ssh "${XDG_CONFIG_HOME:?}/baremtty"
    start_app -e sh -c 'cat >shell.typed'
    pane s
    type_keys -M ctrl n -m ctrl
    type_keys -k Return # the address is missing
    type_keys 'root@example.org' -k Return
    wait_for test -s "$XDG_CONFIG_HOME/baremtty/servers.toml"
    [ "$(servers_file)" = "$(printf '# Servers for the list of baremTTY (Ctrl+Shift+S).\n\n["example.org"]\naddress = "example.org"\nuser = "root"')" ] || fail "the file has $(servers_file)"
    [ "$(stat -c %a "$XDG_CONFIG_HOME/baremtty/servers.toml")" = 600 ] || fail 'others can read the file'
    [ "$(find "$XDG_CONFIG_HOME/baremtty" -type f | wc -l)" = 1 ] || fail 'another file was left'
    type_keys -k Return
    expect_file call.0 '-o ServerAliveInterval=15 -l root -- example.org'
    window kill
    window kill
    finish
}

connects_again() {
    servers
    start_app -e sh -c 'cat >shell.typed'
    pane s
    type_keys -k Return
    expect_file call.0 '-l root -- 198.51.100.4'
    type_keys 'full' -k Return 'end 255' -k Return
    sleep 0.2
    # What was there before is still there, and nothing but Enter starts it again.
    expect_pixel 9 47 e5626b
    type_keys 'lost' -k space -k Up -k Escape
    [ "$(calls)" = 1 ] || fail 'it was connected again without being asked for'
    type_keys -k Return
    expect_file call.1 '-l root -- 198.51.100.4'
    expect_file size.1 '27 100'
    type_keys 'back' -k Return
    expect_file typed.1 'back'
    expect_pixel 9 47 e5626b
    # A program on the other side has ended with some other status: this is no accident.
    type_keys 'kill KILL' -k Return
    sleep 0.2
    type_keys -k Return
    wait_for test -s call.2
    type_keys 'end 255' -k Return
    sleep 0.2
    type_keys -M ctrl d -m ctrl
    sleep 0.2
    type_keys 'for the shell' -k Return
    window kill
    window kill
    finish
    expect_file shell.typed 'for the shell'
    expect tabs 1
}

# The last pane stays as well, and the window can be resized meanwhile.
keeps_lost_connections() {
    servers
    start_app -e sh -c 'read _'
    pane s
    type_keys -k Return
    wait_for test -s call.0
    pane o
    type_keys -M alt -k 1 -m alt
    type_keys -k Return # ends the shell of the first tab
    sleep 0.2
    type_keys -M ctrl -M shift -k Left -m shift -m ctrl
    type_keys 'end 255' -k Return
    sleep 0.2
    window 'resize set 700 400'
    sleep 0.3
    type_keys -k Return
    wait_for test -s size.1
    [ "$(cat size.1)" != "$(cat size.0)" ] || fail 'the server does not know the new size'
    type_keys 'end 255' -k Return
    sleep 0.2
    # Nothing is lost with it.
    pane w
    window kill
    window kill
    finish
    expect panes 1
}

connects_a_second_time() {
    servers
    start_app -e sh -c 'cat >shell.typed'
    pane d # there is no connection
    [ "$(calls)" = 0 ] || fail 'the shell is no connection'
    pane s
    type_keys -k Return
    wait_for test -s call.0
    pane d
    expect_file call.1 '-l root -- 198.51.100.4'
    type_keys 'second' -k Return
    expect_file typed.1 second
    window kill
    window kill
    finish
    expect tabs 3
}

# The line above the text and the stripe of the tab have the color of the server.
colors_servers() {
    servers
    start_app -e sh -c 'cat >shell.typed'
    pane s
    expect_pixel 121 170 ff0000 # in the list
    type_keys -k Return
    wait_for test -s call.0
    sleep 0.2
    expect_pixel 300 31 ff0000
    expect_pixel 700 35 ff0000
    expect_pixel 700 39 10141a
    pane s
    type_keys staging
    pane o
    wait_for test -s call.1
    sleep 0.2
    expect_pixel 100 37 ff0000
    [ "$(cat size.1)" = '28 48' ] || fail "the pane without a color has $(cat size.1)"
    type_keys -M alt -k 1 -m alt
    sleep 0.2
    expect_pixel 700 39 10141a
    window kill
    window kill
    finish
}

points_at_servers() {
    servers
    start_app -e sh -c 'cat >shell.typed'
    attach_pointer
    pane s
    cursor 300 190 # the second row
    expect_pixel 600 186 2f4c6e
    click
    expect_file call.0 '-- 198.51.100.5'
    pane s
    cursor 20 500 # next to the list
    click
    type_keys 'after' -k Return
    expect_file typed.0 after
    [ "$(calls)" = 1 ] || fail 'a click outside has connected'
    window kill
    window kill
    finish
}

# The window as a whole is drawn anew when the list closes, and output below the list does not cover it.
draws_the_list() {
    servers
    printf '#!/bin/sh\nstty -echo; i=0; while [ ! -e stop ]; do i=$((i + 1)); printf "\\033[H\\033[4%%dm%%4000s" $((i %% 7 + 1)) ""; sleep 0.01; done; printf "\\033[m\\033[2J\\033[H"; : >stopped; read -r _\n' >paint
    chmod +x paint
    start_app -e ./paint
    pane s
    for _ in 1 2 3 4 5; do expect_pixel 700 245 1a2029; done
    type_keys sta
    for _ in 1 2 3 4 5; do expect_pixel 700 245 1a2029; done
    : >stop
    wait_for test -e stopped
    type_keys -k Escape
    sleep 0.3
    grim -t ppm -g '100,80 924x540' - | tail -c +16 | od -An -v -tx1 -w3 | sort | uniq -c | sort -rn >colors
    [ "$(wc -l <colors)" -lt 6 ] || fail "something is left of the list: $(cat colors)"
    window kill
    window kill
    finish
}

# In a window without room for it, the list cannot be seen, but nothing fails.
fits_the_list() {
    servers
    start_app -e sh -c 'cat >shell.typed'
    attach_pointer
    window 'resize set 60 40'
    sleep 0.2
    pane s
    type_keys -k Down -k Down -k End -k Page_Up x -k BackSpace
    cursor 462 278 # the middle stays where it was
    click
    type_keys -k Escape
    pane s
    type_keys -M ctrl n -m ctrl
    type_keys -k Tab a -k Tab b -k Tab -k Tab -k Right -k Tab -k Right
    swaymsg -q 'output * scale 2'
    sleep 0.3
    window 'resize set 300 150'
    sleep 0.2
    type_keys -k Escape
    swaymsg -q 'output * scale 1'
    window 'resize set 924 556'
    sleep 0.3
    expect_pixel 700 245 1a2029
    type_keys -k Escape
    sleep 0.2
    expect_pixel 700 245 10141a
    window kill
    window kill
    finish
}

leaks_no_servers() {
    command -v valgrind >/dev/null || { echo '  valgrind is not installed' >&2; exit 77; }
    servers
    touch .ssh/work .ssh/work.pub
    wrapper='valgrind --quiet --error-exitcode=99 --leak-check=full --errors-for-leak-kinds=definite'
    start_app -e sh -c 'cat >shell.typed'
    pane s
    sleep 0.5
    type_keys x -k BackSpace -k Down
    type_keys -M ctrl e -m ctrl
    type_keys -k Tab -k BackSpace 7 -k Up -k Return
    sleep 0.3
    type_keys -k Escape
    pane s
    type_keys -M ctrl n -m ctrl
    pane s # closes the form as well
    pane s
    type_keys -k Return
    wait_for test -s call.0
    type_keys 'end 255' -k Return
    sleep 0.3
    type_keys -k Return
    wait_for test -s call.1
    pane d
    wait_for test -s call.2
    pane s
    type_keys staging
    pane o
    wait_for test -s call.3
    type_keys 'end 0' -k Return
    sleep 0.3
    pane s
    window kill
    window kill
    finish
}

# A real connection breaks and comes back.
works_with_servers() {
    local server=/usr/sbin/sshd
    [ -x "$server" ] || { echo '  sshd is not installed' >&2; exit 77; }
    servers
    ssh-keygen -q -t ed25519 -N '' -f host || fail 'cannot make a key'
    ssh-keygen -q -t ed25519 -N '' -f .ssh/key || fail 'cannot make a key'
    echo "server $(cat host.pub)" >known
    printf '%s\n' "HostKey $PWD/host" "AuthorizedKeysFile $PWD/.ssh/key.pub" "SetEnv HOME=$PWD" 'StrictModes no' 'UsePAM no' 'PasswordAuthentication no' \
        'KbdInteractiveAuthentication no' 'PermitUserRC no' 'PidFile none' "ForceCommand cd '$PWD' && exec bash --norc remote.sh" >sshd_config
    printf '%s\n' 'Host server' "User $(id -un)" 'IdentityFile ~/.ssh/key' 'IdentityAgent none' 'IdentitiesOnly yes' "UserKnownHostsFile $PWD/known" \
        'GlobalKnownHostsFile /dev/null' 'StrictHostKeyChecking yes' "ProxyCommand $server -i -f $PWD/sshd_config -E $PWD/sshd.log" >.ssh/config
    cat >remote.sh <<'EOF'
n=$(ls | grep -c ^login)
echo $PPID >"login.$n"
printf '\033[41mremote\033[m\r\n'
while read -r line; do [ "$line" = exit ] && exit 3; echo "$line" >"remote.$n"; done
EOF
    # The home directory of ssh is not the variable but that of the account.
    printf '#!/bin/sh\nexec /usr/bin/ssh -F "%s/.ssh/config" "$@"\n' "$PWD" >bin/ssh
    sed -i "s|~/|$PWD/|" .ssh/config
    printf '[server]\ncolor = "#00ff00"\n' >"$XDG_CONFIG_HOME/baremtty/servers.toml"
    start_app -e bash --norc --noprofile
    pane s
    type_keys -k Return
    wait_for test -s login.0
    kill "$(cat login.0)"
    sleep 0.4
    type_keys -k Return
    wait_for test -s login.1
    type_keys 'again' -k Return
    expect_file remote.1 again
    expect_pixel 700 35 00ff00
    type_keys exit -k Return
    sleep 0.4
    # The same for one that was typed in a shell.
    type_keys 'ssh server' -k Return
    wait_for test -s login.2
    pane d
    wait_for test -s login.3
    sleep 0.2
    expect_pixel 700 35 00ff00
    type_keys 'both' -k Return
    expect_file remote.3 both
    type_keys exit -k Return
    sleep 0.4
    type_keys exit -k Return
    # A command on the other side is not started a second time.
    type_keys 'ssh server sleep 1000' -k Return
    wait_for test -s login.4
    pane d
    sleep 0.3
    [ ! -e login.5 ] || fail 'a command was started again'
    window kill
    window kill
    finish
    expect tabs 1
}

# ---- Scenarios: images ----

# Single pixels, enlarged to whole cells: red, green and blue are /wAA, AP8A and AAD/ in base64.
image() { printf '\033_G%s,q=2;%s\033\134' "f=24,s=1,v=1,$1" "$2"; }

shows_images() {
    {
        printf 'a'
        image a=T,c=4,r=2 /wAA
        printf 'b\r\n'
        printf '\033[48;2;0;0;255m    \033[4D' # half transparent, over a colored background
        printf '\033_Ga=T,f=32,s=1,v=1,c=2,r=1,q=2;/wAAgA==\033\\\033[m\r\n\n'
        # Below the text and above the background, then below both.
        image a=T,c=6,r=1,z=-1,C=1 AP8A
        printf '\033[7m \033[m  \r\n'
        image a=T,c=6,r=1,z=-1073741825,C=1 AP8A
        printf '\033[41m \033[m \r\n'
        # Two rows of cells with different halves.
        printf '\033_Ga=T,f=24,s=1,v=2,c=1,r=2,k=2,q=2;/wAAAP8A\033\\\r\n'
    } >pictures
    start_app -e sh -c 'cat pictures; read _; seq 30; read _; printf "\033[2J"; read _'
    expect_cell 0 0 10141a
    expect_cell 1 0 ff0000
    expect_cell 4 1 ff0000
    expect_cell 5 0 10141a
    expect_cell 1 2 80007f
    expect_cell 2 2 0000ff
    expect_cell 0 4 00ff00
    expect_cell 5 4 00ff00
    expect_cell 6 4 10141a
    expect_cell 0 5 e5626b
    expect_cell 1 5 00ff00
    expect_cell 0 6 ff0000
    expect_cell 0 7 00ff00
    new_tab # and back
    sleep 0.2
    type_keys -M ctrl -M shift w -m shift -m ctrl
    sleep 0.3
    expect_cell 1 0 ff0000
    expect_cell 0 7 00ff00
    type_keys -k Return
    sleep 0.2
    expect_cell 0 7 10141a
    attach_pointer
    cursor 300 300
    type_keys -M shift -k Home -m shift # into the history
    expect_cell 1 0 ff0000
    expect_cell 0 6 ff0000
    scroll 1 # three lines: only the last ones of each image are left
    expect_cell 1 0 10141a
    expect_cell 0 3 ff0000
    expect_cell 0 4 00ff00
    type_keys -k Return # clears the screen, not the history
    sleep 0.2
    type_keys -M shift -k Home -m shift
    expect_cell 4 1 ff0000
    window kill
    finish
    expect scaled_image_bytes $((4 * 9 * 18 * (4 * 2 + 2 + 6 + 6 + 2)))
}

# With the character that stands for a part of an image, as tmux prints it.
images_as_text() {
    {
        image a=T,U=1,i=7,c=3,r=2 /wAA
        printf 'x\033[38;5;7m\364\216\273\256\314\205\364\216\273\256\364\216\273\256\033[mx\r\n'
        printf 'x\033[38;5;7m\364\216\273\256\314\215\364\216\273\256\033[mx\r\n'
        printf '\033[38;5;9m\364\216\273\256\314\205\033[m' # there is no such image
    } >pictures
    start_app -e sh -c 'cat pictures; read _; printf "\033[H\033[L"; read _'
    # A square in 3x2 cells is as wide as they are, and in the middle of 36 pixels.
    expect_pixel $((8 + 9)) $((8 + 3)) 10141a
    expect_pixel $((8 + 9)) $((8 + 4)) ff0000
    expect_pixel $((8 + 9 * 4 - 1)) $((8 + 4)) ff0000
    expect_pixel $((8 + 9 * 4)) $((8 + 4)) 10141a
    expect_cell 2 1 ff0000
    expect_cell 3 1 10141a # not printed
    expect_cell 0 2 10141a
    type_keys -k Return # inserts a line above
    sleep 0.2
    expect_pixel $((8 + 9)) $((8 + 4)) 10141a
    expect_pixel $((8 + 9)) $((8 + 18 + 4)) ff0000
    expect_cell 2 2 ff0000
    window kill
    finish
}

reads_image_files() {
    printf '\377\000\000' >picture
    show="printf '\\033_Ga=T,f=24,s=1,v=1,c=2,r=1,i=1,t=f;%s\\033\\\\' $(printf %s "$PWD/picture" | base64 -w0); stty raw -echo; head -c 40 >answer; sleep 9"
    start_app -e sh -c "$show"
    wait_for grep -q ENOTSUP answer
    expect_cell 0 0 10141a
    window kill
    finish
    start_app --set=security.image_files=true -e sh -c "$show"
    sleep 0.2
    expect_cell 0 0 ff0000
    window kill
    finish
    [ -e picture ] || fail 'the file is gone'
}

leaks_no_images() {
    command -v valgrind >/dev/null || { echo "  valgrind is not installed" >&2; exit 77; }
    {
        image a=T,c=9,r=4 /wAA
        image a=T,c=9,r=4,i=1 /wAA
        image a=T,c=9,r=4,i=1 AP8A
        image a=T,U=1,i=7,c=3,r=2 /wAA
        printf '\033[38;5;7m\364\216\273\256\314\205\033[m\r\n'
        printf '\033_Ga=T,f=100,i=3;iVBORw0KGgo=\033\134'
        printf '\033_Ga=T,f=24,s=9,v=9,m=1;AAAA\033\134' # never finished
    } >pictures
    wrapper="valgrind --quiet --error-exitcode=99 --leak-check=full --errors-for-leak-kinds=definite"
    start_app -e sh -c 'cat pictures; sleep 0.5; seq 100; cat pictures; read _'
    sleep 1
    type_keys -M shift -k Home -m shift
    sleep 0.3
    window kill
    finish
}

# ---- Scenarios: the demonstration of milestone 0.1 ----

draws() {
    start_demo
    expect_pixel 5 45 1a2029    # header
    expect_pixel 30 280 4fc3f7  # first swatch
    expect_pixel 30 335 962b2b  # a0e53935 blended over the background 10141a
    expect_pixel 0 300 2c3644   # border
    expect_pixel 959 599 2c3644 # last pixel of the framebuffer
    expect_pixel 960 599 203040 # compositor background right next to it
    window kill
    finish
    expect window 960x600
}

resizes() {
    start_demo
    local size
    for size in "333 217" "1601 901" "1 1" "64 1000" "801 533"; do
        window "resize set $size"
        sleep 0.15
    done
    window 'move position 100 80' # resizing is centered
    sleep 0.15
    expect_pixel 800 532 2c3644
    expect_pixel 801 532 203040
    window kill
    finish
    expect window 801x533
    [ "$(reported resizes)" -ge 5 ] || fail "only $(reported resizes) resizes were seen"
    # At most three buffers of the current size, nothing left of the larger ones.
    [ "$(reported buffer_bytes)" -le $((3 * 2 * 1048576)) ] || fail "$(reported buffer_bytes) bytes are still allocated"
}

keyboard() {
    start_demo
    type_keys 'Hey, ~żx' -k BackSpace -M alt -k Right -k Right -k Left -m alt
    expect_pixel 61 269 d7dee8 # outline of the second swatch
    type_keys -k Escape
    finish
    expect text 'Hey, ~ż'
    expect accent 1
}

# Holds a key for a second. How often it repeats is up to the compositor, sway's defaults are 25
# times per second after 600 ms.
repeats() {
    start_demo
    type_keys -P x -s 1000 -p x
    sleep 0.3 # the released key must not go on
    window kill
    finish
    local count
    count=$(reported text_bytes)
    [ "$count" -ge 6 ] && [ "$count" -le 14 ] || fail "the key was repeated $count times"
}

pastes() {
    start_demo
    press_paste # an empty clipboard is harmless
    printf 'Zażółć\r\n\tgęślą\033' | wl-copy --type 'text/plain;charset=utf-8'
    press_paste
    type_keys '!'
    window kill
    finish
    expect text 'Zażółć\n    gęślą!'
}

# More than any pipe buffer holds, so it arrives in many parts.
pastes_a_lot() {
    start_demo
    seq 100000 | wl-copy
    press_paste
    window kill
    finish
    expect text_bytes 588895
    expect text_rows 100001
}

# The owner of the clipboard is stopped and never delivers. The window must keep working.
pastes_nothing() {
    start_demo
    echo late | wl-copy --foreground &
    owner_pid=$!
    sleep 0.3
    kill -STOP "$owner_pid"
    press_paste
    type_keys 'ok'
    window kill
    finish
    expect text ok
}

# Moves the cursor with keys and clicks and edits in the middle of the text.
edits() {
    start_demo
    attach_pointer
    type_keys 'hello brave new world' -M ctrl -k Left -k BackSpace -m ctrl # removes "new "
    type_keys -k Left -k Left -k BackSpace                                 # and the "v"
    wtype -s 300 -k Home -s 700 &
    sleep 0.6
    expect_pixel 535 89 4fc3f7 # with focus the cursor fills the first cell
    wait $!
    sleep 0.1
    expect_pixel 528 88 4fc3f7 # without it is an outline
    expect_pixel 535 89 0b0e13
    type_keys -k Delete -k Right
    expect_pixel 528 88 0b0e13
    cursor 550 96 # the third character of the first row
    button press
    button release
    type_keys X -k Return -k Up -k End '!' -M ctrl -k End -m ctrl '.'
    window kill
    finish
    expect text 'elX!\nlo brae world.'
    expect text_cursor 19
}

# The font draws U+2588 as a full cell, which makes the text visible in a single pixel. The first
# of 200 lines has such a block in its second cell, the others are blank there.
scrolls() {
    start_demo
    attach_pointer
    { echo ' █'; seq 198 | sed 's/^/   /'; printf '   end'; } | wl-copy
    press_paste
    expect_pixel 541 92 0b0e13  # the end is shown, so the first line is not
    expect_pixel 922 100 1a2029 # top of the scroll bar: only the track
    expect_pixel 922 560 56657a # bottom: the thumb

    type_keys -M ctrl -k Home -m ctrl
    expect_pixel 541 92 4fc3f7
    expect_pixel 922 92 56657a
    type_keys -M alt -k Right -m alt
    expect_pixel 541 92 81c784 # text has the selected color
    cursor 700 300
    scroll 1
    expect_pixel 541 92 0b0e13
    scroll -1
    expect_pixel 541 92 81c784
    scroll 1000
    expect_pixel 922 560 56657a
    type_keys a # typing brings the cursor back into view, it is still in the first cell
    expect_pixel 550 92 81c784

    # Drag the thumb to the bottom, to the top and half way back.
    cursor 922 95
    button press
    cursor 922 590
    expect_pixel 922 560 81c784
    cursor 922 60
    expect_pixel 550 92 81c784
    cursor 922 300
    button release
    cursor 700 300
    window kill
    finish
    expect text_rows 200
    expect text_cursor 1
    local first visible
    first=$(reported text_first_row)
    visible=$(reported text_rows_visible)
    [ "$visible" -ge 20 ] || fail "only $visible rows are visible"
    [ "$first" -gt 60 ] && [ "$first" -lt 120 ] || fail "row $first is the first one after dragging"
}

pointer() {
    start_demo
    attach_pointer
    cursor 160 288
    expect_pixel 149 280 ffaf95 # the fourth swatch, highlighted
    button press
    button release
    cursor 500 500
    expect_pixel 149 280 ff8a65 # no longer highlighted
    expect_pixel 141 269 d7dee8 # but selected
    window kill
    finish
    expect accent 3
}

# Absolute pointer positions are rounded by the compositor, hence the tolerance of two pixels.
drags() {
    start_demo
    attach_pointer
    # Drag the header by 50,30.
    cursor 400 20
    button press
    cursor 450 50
    button release
    expect_pixel 47 100 203040 # left of the moved window
    expect_pixel 53 45 1a2029  # its header
    expect_pixel 53 27 203040  # above it
    # Drag the bottom right corner by -160,-100.
    window 'move position 100 80'
    cursor 957 597
    button press
    cursor 797 497
    button release
    window kill
    finish
    local width height
    IFS=x read -r width height <<<"$(reported window)"
    [ $((width - 798)) -le 4 ] && [ $((width - 798)) -ge 0 ] && [ $((height - 498)) -le 4 ] && [ $((height - 498)) -ge 0 ] ||
        fail "window is ${width}x$height, expected about 800x500"
}

scales() {
    start_demo
    swaymsg -q 'output HEADLESS-1 scale 2'
    sleep 0.3
    expect_pixel 30 280 4fc3f7
    window kill
    finish
    expect scale 2
    expect window 960x600
}

closes() {
    start_demo
    window kill
    finish
}

reports_crashes() {
    # shellcheck disable=SC2016
    start_app -e bash -c 'trap "echo hup >signal; exit" HUP; echo secret-in-the-window; while :; do sleep 0.02; done'
    [ ! -e state ] || fail 'something was written without a crash'
    kill -SEGV "$app_pid"
    finish 139 # not killed by the signal, which could leave a core dump with the text
    wait_for expect_file signal hup
    local report
    report=$(echo state/baremtty/crash-*-*.txt)
    [ "$(stat -c %a "$report")" = 600 ] || fail 'others can read the report'
    grep -q '^SIGSEGV$' "$report" || fail 'the reason is missing'
    grep -q 'Window.*run' "$report" || fail 'the names of the functions are missing'
    ! grep -q 'secret' "$report" || fail 'the report has text of the window'
    grep -qF "there is a report in $PWD/$report" app.log || fail 'nobody was told'
    start_app
    expect_pixel 9 530 3b4656 # the next window says it in the last row
    type_keys a
    expect_pixel 9 530 10141a
    window kill
    finish
}

compositor_dies() {
    start_demo
    kill -KILL "$sway_pid"
    finish 1
    grep -q 'lost the connection to the compositor' app.log || fail "the reason was not logged"
}

idles() { check_idle --demo; }

# check_idle [options...]: a static window must not wake up at all, which means no context
# switches and no CPU time.
check_idle() {
    activity() { grep ctxt "/proc/$app_pid/status"; cut -d' ' -f14,15 "/proc/$app_pid/stat"; }
    start_app "$@"
    sleep 0.5
    local before after
    before=$(activity)
    sleep 3
    after=$(activity)
    [ "$before" = "$after" ] || fail "the process ran while idle: $before -> $after"
    window kill
    finish
}

# The headless output refreshes at 60 Hz: 120 frames take two seconds, not less.
paces() {
    start_app --frame-test=120
    finish
    expect frames_submitted 120
    local interval
    interval=$(sed -n 's/^callback_interval_us median=\([0-9]*\).*/\1/p' app.log)
    [ "$interval" -ge 15000 ] && [ "$interval" -le 18500 ] || fail "median callback interval is $interval us"
}

no_display() {
    WAYLAND_DISPLAY=does-not-exist "$app" >stdout.log 2>app.log
    [ $? -eq 1 ] || fail "wrong exit status"
    grep -q 'cannot connect to a Wayland compositor' app.log || fail "the reason was not logged"
}

bad_font() {
    "$app" --font=/does/not/exist >stdout.log 2>app.log
    [ $? -eq 1 ] || fail "wrong exit status"
    grep -q "cannot load font '/does/not/exist'" app.log || fail "the reason was not logged"
}

# On an emulated CPU without AVX any AVX instruction raises SIGILL.
without_avx2() {
    command -v qemu-x86_64 >/dev/null || { echo "  qemu-x86_64 is not installed" >&2; exit 77; }
    wrapper="qemu-x86_64 -cpu Nehalem"
    start_demo
    expect_pixel 30 335 962b2b
    window kill
    finish
    expect cpu_path sse2

    $wrapper "$app" --cpu-path=avx2 >stdout.log 2>app.log
    [ $? -eq 1 ] || fail "forcing AVX2 did not fail cleanly"
    grep -q 'cannot run the avx2 kernels' app.log || fail "the reason was not logged"
}

# Memory errors and definite leaks over a session with input and a resize.
leaks() {
    command -v valgrind >/dev/null || { echo "  valgrind is not installed" >&2; exit 77; }
    wrapper="valgrind --quiet --error-exitcode=99 --leak-check=full --errors-for-leak-kinds=definite"
    start_demo
    window 'resize set 500 400'
    type_keys 'abc'
    seq 300 | wl-copy
    press_paste
    press_paste
    attach_pointer
    cursor 700 300
    scroll -3
    button press
    button release
    type_keys 'x' -M ctrl -k BackSpace -k Delete -m ctrl -k Up
    window kill
    finish
}

# ---- Runner ----

run() {
    mkdir "$work/$1"
    cd "$work/$1" || exit 1
    case $1 in
        no_display | bad_font) ;;
        *) start_sway ;;
    esac
    "$1"
}

# Some scenarios measure time, which says nothing if too many run at once.
limit=$((2 * $(nproc)))
pids=()
for scenario in "${scenarios[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$limit" ]; do sleep 0.1; done
    (run "$scenario") 2>"$work/$scenario.err" &
    pids+=($!)
done

# Nothing takes that long unless it hangs.
# It must not keep the output open, or whoever reads it waits as well.
(
    trap 'kill $!; exit' TERM
    sleep 90 &
    wait
    kill "${pids[@]}"
) >/dev/null 2>&1 &
watchdog=$!

failed=0
for i in "${!scenarios[@]}"; do
    wait "${pids[$i]}"
    case $? in
        0) result=PASS ;;
        77) result=SKIPPED ;;
        *) result=FAIL failed=1 ;;
    esac
    echo "$result ${scenarios[$i]}"
    [ $result = PASS ] || cat "$work/${scenarios[$i]}.err"
done
kill $watchdog
exit $failed
