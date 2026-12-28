#!/usr/bin/env python3
"""Checks that installed applications look the same as in tmux, an independent implementation.

usage: applications.py <screen_dump binary> [NAME...]

Every application runs in a tmux of its own, with TERM=xterm-256color, an empty home directory and
the keys below. tmux answers its questions and records its output. Then the terminal core interprets
the same bytes, and the text of both screens has to be the same, at the end and in between.

This shows that the output of the program is understood. It does not show colors, and nothing about
the keyboard or the mouse in a real window; docs/compatibility.md says what was checked how.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

COLUMNS, ROWS = 100, 30

# What agents for programming print, imitated by hand: a box with a prompt that is drawn again and
# again below the text, a spinner, diffs, tables and links. No agent is started and none is asked.
AGENT = r"""
import sys, time
w = sys.stdout.write
def frame(text, spinner, prompt):
    lines = [f"\x1b[38;2;215;119;87m{spinner}\x1b[39m \x1b[2m{text}\x1b[22m", "", "\x1b[38;5;244m╭" + "─" * 60 + "╮\x1b[39m",
             "\x1b[38;5;244m│\x1b[39m > " + prompt.ljust(57) + "\x1b[38;5;244m│\x1b[39m", "\x1b[38;5;244m╰" + "─" * 60 + "╯\x1b[39m", "  \x1b[2m? for shortcuts\x1b[22m"]
    return lines
w("\x1b[?2004h\x1b[?1004h\x1b[?25l\x1b[>1u")
shown = 0
def draw(lines, above=()):
    global shown
    w("\x1b[?2026h" + ("\x1b[2K\x1b[1A" * (shown - 1) + "\x1b[2K\x1b[G" if shown else ""))
    for line in above: w(line + "\r\n")
    w("\r\n".join(lines) + "\x1b[?2026l"); sys.stdout.flush(); shown = len(lines)
answer = ["\x1b[1m● Editing\x1b[22m src/main.c", "  ⎿  \x1b[48;2;34;92;43m+ int x = 1;\x1b[49m", "     \x1b[48;2;122;41;54m- int x = 0;\x1b[49m",
          "┌──────┬───────┐", "│ Name │ Größe │", "├──────┼───────┤", "│ 世界 │    12 │", "└──────┴───────┘",
          "See \x1b]8;;https://example.com/\x1b\\the documentation\x1b]8;;\x1b\\.", "\x1b[3mitalic\x1b[23m \x1b[4mline\x1b[24m \x1b[7m inverse \x1b[27m"]
for i in range(40):
    draw(frame("Thinking… (%ds · esc to interrupt)" % i, "✻✽✶✳✢·"[i % 6], "fix the bug"[: i % 12]), [answer[i // 4]] if i % 4 == 0 else [])
    time.sleep(0.01)
w("\r\n\x1b[<u\x1b[?25h\x1b[?1004l\x1b[?2004l"); sys.stdout.flush()
"""

EDITING = [["ihello", "Escape", "yyp", "3p"], [":set number", "Enter"], [":split", "Enter"], ["dd", "u"], [":edit repository/file.c", "Enter", ":syntax on", "Enter"],
           ["C-d", "C-d", "C-u"], ["/größe2", "Enter", "n"], ["Oé 世界 👩\u200d👩\u200d👧 x", "Escape"], ["V", "5j", ">"], [":vsplit", "Enter", "C-w", "l", "G"], [":only", "Enter", "zz", "10x"]]

# Settings as people have them: plugins and themes from the packages of the distribution.
SETTINGS = {
    "zsh/.zshrc": r"""
HISTFILE=; POWERLEVEL9K_MODE=awesome-patched
POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=(dir vcs); POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=(status history); POWERLEVEL9K_PROMPT_ON_NEWLINE=true
autoload -U compinit; compinit -u -D; zstyle ':completion:*' menu select; zstyle ':completion:*' list-colors 'di=1;34'
source /usr/share/powerlevel9k/powerlevel9k.zsh-theme
source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
""",
    "starship.bash": 'eval "$(starship init bash)"\n',
    "starship.fish": "starship init fish | source\n",
    "vimrc": """
set nocompatible encoding=utf-8 laststatus=2 updatetime=100 mouse=a termguicolors cursorline number list listchars=tab:→\\ ,trail:·
set rtp+=/usr/share/vim-airline,/usr/share/vim-airline-themes,/usr/share/vim-gitgutter,/usr/share/vim-ctrlp,/usr/share/vim-fugitive
let g:airline_powerline_fonts = 1 | let g:airline#extensions#tabline#enabled = 1 | let g:airline_theme = 'dark'
syntax on
filetype plugin indent on
""",
    "init.lua": """
vim.opt.rtp:append('/usr/share/nvim-lualine')
vim.opt.termguicolors, vim.opt.cursorline, vim.opt.number, vim.opt.signcolumn, vim.opt.list = true, true, true, 'yes', true
require('lualine').setup({ options = { icons_enabled = true }, tabline = { lualine_a = { 'buffers' } } })
vim.diagnostic.config({ virtual_text = true })
vim.api.nvim_create_autocmd('BufReadPost', { callback = function(e)
    vim.diagnostic.set(vim.api.nvim_create_namespace('x'), e.buf, { { lnum = 2, col = 0, message = 'größe is not used 世界', severity = 1 } })
end })
""",
    "config/lazygit/config.yml": "git: {autoFetch: false, autoRefresh: false}\ndisableStartupPopups: true\nupdate: {method: never}\n",
}
PROGRAMS = {"zsh, plugins": "zsh", "fzf": "fzf", "tig": "tig", "git, delta": "delta"}
PROMPTS = [["echo größe", "Enter"], ["cd repository", "Enter"], ["ls /etc/s", "Tab", "Tab"], ["C-c", "false", "Enter"], ["echo 'open"], ["C-c", "clear", "Enter"]]

# Name: the command, then keys for `tmux send-keys`, each group followed by a comparison. Then
# how many seconds without output mean that the program is ready, if not 0.3, and files it needs.
APPLICATIONS = {
    "bash": ("bash --norc --noprofile -i", [["echo hello wörld", "Enter"], ["ls -la /etc | head -20", "Enter"], ["echo abc def", "C-a", "C-k", "C-y", "M-b", "X", "Enter"],
                                             ["C-r", "wör"], ["C-g", "clear", "Enter"]]),
    "readline": ("python3 -q -I", [["print('ab' * 60)", "Enter"], ["for i in range(3):", "Enter", " print(i)", "Enter", "Enter"], ["Up", "Up", "C-a"]]),
    "less": ("less /etc/services", [[], ["Space", "Space"], ["b", "/tcp", "Enter"], ["n", "G"], ["g", "100", "g"]]),
    "man": ("man bash", [[], ["Space", "j", "j"], ["/HISTORY", "Enter"]]),
    "nano": ("nano sample.txt", [["one two", "Enter", "three wörld 世界", "Enter"], ["Up", "Up", "End", " more"], ["C-w", "three", "Enter"], ["C-k", "C-u", "C-u"], ["C-g"]]),
    "vim": ("vim -u NONE sample.txt", EDITING),
    "nvim": ("nvim -u NONE sample.txt", EDITING),
    "zsh": ("zsh -f", [["echo hello", "Enter"], ["ls /etc | head", "Enter"], ["C-r", "hel"], ["C-c", "autoload -U compinit; compinit -D; zstyle ':completion:*' menu select", "Enter"],
                         ["ls /etc/s", "Tab", "Tab"], ["Down", "Right"], ["C-c", "print -P '%F{red}größe%f 世界'", "Enter"]], 1),
    "fish": ("fish --no-config", [["echo hello", "Enter"], ["ls /etc | head", "Enter"], ["ls /etc/s", "Tab"], ["Tab", "Down"], ["Escape", "C-u", "echo 'größe 世界'", "Enter"], ["ec"]]),
    "zsh, plugins": ("ZDOTDIR=$HOME/zsh zsh", [*PROMPTS, ["ec"], ["Right", "C-u"]], 1, "/usr/share/powerlevel9k", "/usr/share/zsh-autosuggestions", "/usr/share/zsh-syntax-highlighting"),
    "bash, starship": ("bash --noprofile --rcfile starship.bash -i", PROMPTS, 1, "/usr/bin/starship"),
    "fish, starship": ("fish --no-config --init-command 'source starship.fish'", PROMPTS, 1, "/usr/bin/starship"),
    "vim, plugins": ("vim -u vimrc repository/file.c", [[], ["ddjdd", "yyP"], [":vsplit", "Enter", "V", "3j"], ["Escape", "C-p"], ["fi"], ["Escape", ":Git", "Enter"], [":tabnew", "Enter", "iwörld 世界", "Escape"]],
                     1.5, "/usr/share/vim-airline", "/usr/share/vim-gitgutter", "/usr/share/vim-ctrlp", "/usr/share/vim-fugitive"),
    "nvim, plugins": ("nvim -u init.lua repository/file.c", [[], ["ddjdd", "yyP"], [":vsplit", "Enter", "V", "3j"], ["Escape", ":edit sample.txt", "Enter", "iwörld 世界"], ["Escape", ":h", "Enter"]], 1, "/usr/share/nvim-lualine"),
    "fzf": ("seq -f 'größe %g 世界' 1000 | fzf --multi --border --preview 'seq {2}'", [[], ["7"], ["Tab", "Tab", "Up"], ["C-u", "C-k", "C-k"]]),
    "mc": ("mc --nosubshell repository /usr/share", [[], ["Down", "Down", "F3"], ["F10", "F9", "Enter"], ["Escape", "Escape", "Tab", "End"], ["F1"]], 1),
    "ranger": ("ranger --clean repository", [[], ["j", "j"], ["g", "/"], ["?"]], 1),
    "lazygit": ("lazygit --path repository", [[], ["2", "Enter"], ["Escape", "4", "j", "j"], ["Enter"], ["?"]], 1),
    "tig": ("cd repository && tig", [[], ["j", "j", "Enter"], ["Space"], ["h"]], 0.5),
    "git, delta": ("git -C repository -c color.ui=always show | delta --paging=always --side-by-side --line-numbers --width 100", [[], ["Space"]]),
    # These stand still, or the numbers would change all the time.
    "htop": ("htop --delay=100", [["F2"], ["Down", "Down", "Right"], ["Escape", "F1"]]),
    "top": ("top -d 100", [["h"]]),
    "btop": ("btop --force-utf --update 86400000", [[], ["Down", "Down"], ["Escape"]], 2.5),
    "tmux": ("tmux -L inner -f /dev/null new-session 'bash --norc --noprofile'", [["C-b", "%"], ["echo right", "Enter"], ["C-b", '"', "seq 40", "Enter"], ["C-b", "Left"]]),
    "git log": ("git -C repository log --graph --stat -p --color=always", [[], ["Space"], ["G"]]),
    "git add -p": ("git -C repository add -p", [["?"], ["y"]]),
    "tabs": ("printf 'a\\tb\\n世界\\tc\\n1234567\\t|\\n'; read _", [[]]),
    "whiptail": ("whiptail --title Menü --menu Choose 20 60 10 1 one 2 two 3 dröi", [[], ["Down", "Down"]]),
    "gdb": ("gdb -q -nx -tui -ex 'layout asm' /bin/true", [["help", "Enter"], ["C-l"]]),
    "agent, synthetic": ("python3 -I agent.py; read _", [[]]),
}


def prepare(home):
    (home / "agent.py").write_text(AGENT)
    for name, text in SETTINGS.items():
        (home / name).parent.mkdir(parents=True, exist_ok=True)
        (home / name).write_text(text)
    # Its clock would print something every second.
    (home / "config/btop").mkdir(parents=True)
    (home / "config/btop/btop.conf").write_text('clock_format = ""\n')
    repository = home / "repository"
    environment = {**os.environ, "HOME": str(home), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z",
                   "GIT_COMMITTER_DATE": "2026-01-01T00:00:00Z"}
    def git(*arguments):
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-C", str(repository), *arguments], env=environment, check=True, capture_output=True)
    repository.mkdir()
    git("init", "-q")
    for i in range(12):
        (repository / "file.c").write_text("".join(f"int größe{j} = {j * (i + 1) % 7};\n" for j in range(30)))
        git("add", "file.c")
        git("commit", "-q", "-m", f"Change number {i}")
    (repository / "file.c").write_text("".join(f"int größe{j} = {j};\n" for j in range(33)))


LINES = str.maketrans("`afgjklmnopqrstuvwxyz{|}~", "◆▒°±┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·")


def without_tabs(line):
    """tmux remembers that cells were skipped with a tab, and prints it instead of spaces."""
    result, column = "", 0
    for character in line:
        width = 8 - column % 8 if character == "\t" else 0 if unicodedata.combining(character) else 2 if unicodedata.east_asian_width(character) in "WF" else 1
        result += " " * width if character == "\t" else character
        column += width
    return result


def screen_of(captured):
    """The rows of `capture-pane -e`, which marks what was drawn with the line drawing characters."""
    text = re.sub(r"\x1b\[[0-9;:]*m|\x1b\]8;[^\x1b]*\x1b\\", "", captured)
    text = re.sub(r"\x0e([^\x0f]*)\x0f?", lambda match: match[1].translate(LINES), text)
    return [without_tabs(line).rstrip() for line in text.split("\n")[:ROWS]]


def check(dump, name, home):
    command, steps, *more = APPLICATIONS[name]
    pause = more[0] if more else 0.3
    program = PROGRAMS.get(name, command.split()[0])
    if program == "vim" and shutil.which("vim.basic"):  # where Neovim is installed too, `vim` may start that
        command = command.replace("vim", "vim.basic", 1)
    if not shutil.which(program) or not all(map(os.path.exists, more[1:])):
        return "SKIPPED", "not installed"
    # Small images of a system have the program, but no pages.
    if program == "man" and not os.path.exists(subprocess.run(["man", "-w", "bash"], capture_output=True, text=True).stdout.strip()):
        return "SKIPPED", "there is no page about bash"
    server = f"baremtty-app-{os.getpid()}-{abs(hash(name))}"
    record = home / f"record-{abs(hash(name))}"
    environment = {"HOME": str(home), "PATH": os.environ["PATH"], "TERM": "xterm-256color", "LANG": "C.UTF-8", "SHELL": "/bin/sh", "PS1": "$ ", "LESSHISTFILE": "-",
                   "XDG_CONFIG_HOME": str(home / "config"), "XDG_RUNTIME_DIR": str(home), "TMUX_TMPDIR": str(home), "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_PAGER": "less"}

    def tmux(*arguments):
        return subprocess.run(["tmux", "-L", server, "-f", "/dev/null", *arguments], env=environment, cwd=home, capture_output=True, text=True, check=False).stdout

    def settle():
        """Waits until nothing was printed for a while."""
        size, quiet = -1, 0
        for _ in range(200):
            now = record.stat().st_size if record.exists() else 0
            quiet = quiet + 1 if now == size else 0
            size = now
            if quiet * 0.05 >= pause and size:
                return
            time.sleep(0.05)

    try:
        # The program waits until its output is recorded.
        go = home / f"go-{abs(hash(name))}"
        script = f"while [ ! -e {go} ]; do sleep 0.02; done; export TERM=xterm-256color; unset TMUX TMUX_PANE; {command}"
        tmux("new-session", "-d", "-x", str(COLUMNS), "-y", str(ROWS), script)
        tmux("set-option", "-g", "status", "off")
        tmux("resize-window", "-x", str(COLUMNS), "-y", str(ROWS))
        tmux("pipe-pane", "-O", f"cat >{record}")
        time.sleep(0.2)
        go.write_text("")
        settle()
        for number, keys in enumerate(steps):
            for key in keys:
                tmux("send-keys", key)
                time.sleep(0.03)
            settle()
            data = record.read_bytes()
            expected = screen_of(tmux("capture-pane", "-p", "-e"))
            if record.read_bytes() != data:
                return "FAIL", f"step {number + 1}: the program does not come to rest"
            output = subprocess.run([dump, str(COLUMNS), str(ROWS)], input=data, capture_output=True, check=True).stdout.decode()
            actual = [line.rstrip() for line in output.split("\n")[:ROWS]]
            if not any(expected):
                return "FAIL", f"step {number + 1}: nothing on the screen of tmux"
            if actual != expected:
                lines = [f"{mine:<{COLUMNS}} | {theirs}" for mine, theirs in zip(actual, expected) if mine != theirs]
                return "FAIL", f"step {number + 1}: {len(lines)} rows differ, baremTTY on the left\n" + "\n".join(lines[:6])
        return "PASS", f"{len(steps)} screens, {record.stat().st_size} bytes"
    finally:
        tmux("kill-server")
        # A tmux that was itself the program under test has started a server of its own.
        subprocess.run(["tmux", "-L", "inner", "kill-server"], env=environment, cwd=home, capture_output=True, check=False)


def main():
    if not shutil.which("tmux"):
        print("SKIPPED: tmux is not installed")
        sys.exit(77)
    dump = str(Path(sys.argv[1]).resolve())
    names = sys.argv[2:] or list(APPLICATIONS)
    failed = False
    with tempfile.TemporaryDirectory(prefix="applications.", ignore_cleanup_errors=True) as directory:
        def run(numbered):
            home = Path(directory, str(numbered[0]))
            home.mkdir(mode=0o700)
            prepare(home)
            return check(dump, numbered[1], home)

        with ThreadPoolExecutor(4) as pool:
            for name, (result, details) in zip(names, pool.map(run, enumerate(names))):
                failed = failed or result == "FAIL"
                print(f"{result} {name}: {details}", flush=True)
    sys.exit(failed)


main()
