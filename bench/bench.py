# /// script
# requires-python = ">=3.11"
# dependencies = ["pyte==0.8.2"]
# ///
"""Compares weld with a LazyVim setup: the one `install.sh --default` put aside, or ~/.config/nvim.

Both run in the same pseudo-terminal, alone and inside tmux, with the same files and the same keys. Times are read from
outside, when the bytes that draw the result come out of Neovim or tmux, so nothing in either configuration can bias
them. What the terminal emulator needs to paint them is not included.

    uv run bench/bench.py [--rounds 9] [--json out.json] [--lazyvim ~/.config/nvim]

Leave the machine idle while it runs. State, cache and clipboard are isolated from the real ones.
"""

import argparse
import fcntl
import json
import os
import pty
import re
import select
import shutil
import signal
import statistics
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
from pathlib import Path

import pyte

ROOT = Path(__file__).resolve().parent.parent
COLS, ROWS = 160, 45
HOME = Path.home()
# What Neovim asks the terminal; it waits up to 100 ms for these answers when it starts
ANSWERS = {
    b"\x1b]11;?": b"\x1b]11;rgb:2828/2828/2828\x07",  # background colour
    b"\x1b[5n": b"\x1b[0n",  # still there?
    b"\x1b[c": b"\x1b[?62;22c",  # which terminal?
}
FRAME = 10  # milliseconds between two frames at 100 Hz: no key should take longer
# What the user's tmux.conf sets that can change latency. No status line: both ways need the same screen size.
TMUX = """
set -g default-terminal "tmux-256color"
set -ag terminal-overrides ",*:RGB"
set -sg escape-time 10
set -g focus-events on
set -g mouse on
set -g set-clipboard on
set -g allow-passthrough on
set -g extended-keys on
set -g extended-keys-format csi-u
set -g status off
"""
SETUPS = {"lazyvim": ["nvim"], "weld": ["nvim", "-u", str(ROOT / "nvim-config/init.lua")]}

# What pyte cannot parse: strings (OSC, DCS, APC), private CSI and two-byte escapes it does not know.
NOISE = re.compile(rb"\x1b[\]P_^X].*?(?:\x07|\x1b\\)|\x1b\[[<=>?][0-9;:$]*[a-zA-Z~]|\x1b\[[0-9;:]*[ $!'\"][a-zA-Z~]", re.S)
UNFINISHED = re.compile(rb"\x1b(?:[\]P_^X](?:(?!\x07|\x1b\\).)*|\[[0-9;:<=>? $!'\"]*)?$", re.S)
SGR = re.compile(rb"\x1b\[([0-9;:]*)m")


def plain_sgr(match):
    out = []
    for part in match[1].split(b";"):
        sub = part.split(b":")
        if sub[0] in (b"38", b"48") and len(sub) >= 5:
            out += [sub[0], b"2", *sub[-3:]]
        elif sub[0] == b"58":
            continue
        else:
            out.append(sub[0])
    return b"\x1b[" + b";".join(out) + b"m"


class Editor:
    def __init__(self, setup, cwd, args, env, tmux=None):
        self.setup = setup
        self.screen = pyte.Screen(COLS, ROWS)
        self.stream = pyte.ByteStream(self.screen)
        self.chunks, self.rest = [], b""
        self.wake = threading.Condition()
        self.swap = Path(env["XDG_STATE_HOME"], "nvim/swap")
        command = [*SETUPS[setup], *args]
        self.server = tmux and ["tmux", "-L", f"weld-bench-{os.getpid()}"]
        if tmux:
            command = [*self.server, "-f", str(tmux), "new-session", "--", *command]
        self.start = time.perf_counter()
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(cwd)
            time.sleep(0.05)  # let the parent set the size first
            os.execvpe(command[0], command, env)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLS, 0, 0))
        self.start += 0.05
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        while True:
            try:
                data = os.read(self.fd, 1 << 16)
            except OSError:
                data = b""
            now = time.perf_counter()
            for question, answer in ANSWERS.items():
                if question in data:
                    os.write(self.fd, answer)
            with self.wake:
                self.chunks.append((now, data))
                self.wake.notify()
            if not data:
                return

    def feed(self, data):
        data = self.rest + data
        cut = UNFINISHED.search(data)
        self.rest, data = (data[cut.start() :], data[: cut.start()]) if cut else (b"", data)
        self.stream.feed(SGR.sub(plain_sgr, NOISE.sub(b"", data)))

    def until(self, done, timeout=20, what="condition"):
        """Time at which the output that makes `done` true arrived."""
        end = time.perf_counter() + timeout
        while True:
            with self.wake:
                while not self.chunks:
                    if not self.wake.wait(max(0, end - time.perf_counter())) and time.perf_counter() > end:
                        raise TimeoutError(f"{what}\n" + "\n".join(self.lines()))
                at, data = self.chunks.pop(0)
            if not data:
                raise RuntimeError("Neovim exited\n" + "\n".join(self.lines()))
            self.feed(data)
            if done():
                return at
            if time.perf_counter() > end:
                raise TimeoutError(f"{what}\n" + "\n".join(self.lines()))

    def settle(self, quiet=0.5, timeout=2):
        """Read until nothing was drawn for `quiet` seconds; a progress spinner can keep it from ever being quiet."""
        end = time.perf_counter() + timeout
        while time.perf_counter() < end:
            with self.wake:
                if not self.chunks and not self.wake.wait(quiet):
                    return
                chunk = self.chunks.pop(0)[1] if self.chunks else b""
            self.feed(chunk)

    def ready(self):
        """The language server is up and the startup notifications, which would match a search for text, are gone."""
        self.settle(4, 20)

    def send(self, keys):
        now = time.perf_counter()
        os.write(self.fd, keys.encode())
        return now

    def lines(self):
        return self.screen.display

    def has(self, text):
        return any(text in line for line in self.lines())

    def after(self, keys, done, **opts):
        """Milliseconds from `keys` to the screen that satisfies `done`."""
        at = self.send(keys)
        return (self.until(done, what=repr(keys), **opts) - at) * 1000

    def cursor_line(self):
        return self.lines()[self.screen.cursor.y]

    def coloured(self, text):
        for y, line in enumerate(self.lines()):
            x = line.find(text)
            if x >= 0:
                return len({self.screen.buffer[y][i].fg for i in range(x, x + len(text)) if line[i] != " "}) > 1
        return False

    def processes(self):
        """The terminal client and the editor behind it, without the language servers."""
        pids = [self.pid]
        if self.server:
            pane = subprocess.run([*self.server, "display-message", "-p", "#{pane_pid}"], capture_output=True, text=True)
            pids = [int(pane.stdout)]
        for pid in pids:
            try:
                children = Path(f"/proc/{pid}/task/{pid}/children").read_text().split()
            except (FileNotFoundError, ProcessLookupError):  # a command that just ended
                children = []
            for child in children:
                try:
                    if Path(f"/proc/{child}/comm").read_text().strip() == "nvim":
                        pids.append(int(child))
                except (FileNotFoundError, ProcessLookupError):
                    pass
        return pids

    def memory(self):
        """MiB in use."""
        rollups = [Path(f"/proc/{pid}/smaps_rollup").read_text() for pid in self.processes()]
        return sum(int(re.search(r"^Pss:\s+(\d+)", text, re.M)[1]) for text in rollups) / 1024

    def close(self):
        for pid in reversed(self.processes()):  # the editor can outlive its client
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        if self.server:
            subprocess.run([*self.server, "kill-server"], capture_output=True)
        os.waitpid(self.pid, 0)
        os.close(self.fd)
        shutil.rmtree(self.swap, ignore_errors=True)  # else the next run is asked about the killed one


def environment(tmp, setup, lazyvim):
    """The user's environment with this setup as its only Neovim configuration, state, cache and picker history of its
    own, and a clipboard that goes nowhere."""
    base = tmp / setup
    data = base / "data/nvim"
    data.mkdir(parents=True)
    for entry in (HOME / ".local/share/nvim").iterdir():
        if entry.name not in ("snacks", "scratch", "weld"):
            (data / entry.name).symlink_to(entry)
    for name in ("state/nvim/lazy", "cache"):
        (base / name).mkdir(parents=True)
    # lazy.nvim fetches every plugin when the last check is over an hour old
    (base / "state/nvim/lazy/state.json").write_text(json.dumps({"checker": {"last_check": int(time.time())}}))
    config = base / "config"
    config.mkdir()
    for entry in (HOME / ".config").iterdir():
        if entry.name != "nvim":
            (config / entry.name).symlink_to(entry)
    if setup == "lazyvim":
        (config / "nvim").symlink_to(lazyvim)
    tools = tmp / "bin"
    if not tools.exists():
        tools.mkdir()
        for name in ("wl-copy", "wl-paste", "xclip", "xsel"):
            (tools / name).write_text("#!/bin/sh\n[ -t 0 ] || cat >/dev/null\n")
            (tools / name).chmod(0o755)
    env = {k: v for k, v in os.environ.items() if not k.startswith(("TMUX", "NVIM", "VIM", "HERDR", "SSH_"))}
    env.update(
        PATH=f"{tools}:{env['PATH']}",
        TERM="xterm-256color",
        COLORTERM="truecolor",
        XDG_CONFIG_HOME=str(config),
        XDG_DATA_HOME=str(base / "data"),
        XDG_STATE_HOME=str(base / "state"),
        XDG_CACHE_HOME=str(base / "cache"),
    )
    return env


def git(cwd, *args):
    subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=cwd, check=True, capture_output=True)


def lua_module(functions, title):
    body = "\n".join(
        f"function M.handler_{i:05d}(first, second)\n  local total_{i:05d} = first + second -- line {i:05d}\n"
        f"  return total_{i:05d}\nend\n"
        for i in range(functions)
    )
    return f"local M = {{}} -- {title}\n\n{body}\nreturn M\n"


def corpora(tmp):
    """A small Lua project, and every plugin LazyVim installs as one large repository."""
    small, big = tmp / "small", tmp / "big"
    small.mkdir()
    for n in range(20):
        (small / f"mod{n:02d}.lua").write_text(lua_module(300, f"module {n:02d}"))
    # 45,000 lines, 1 MB: under the size where both setups turn features off
    (small / "large.lua").write_text(lua_module(9000, "large file"))
    section = "## Part {0}\n\n| Name | Value |\n|---|---|\n| a | {0} |\n\n- one\n- `two`\n\n```lua\nlocal a = {0}\n```\n\n"
    (small / "guide.md").write_text("# Guide\n\n" + "".join(section.format(n) for n in range(100)))
    shutil.copytree(
        HOME / ".local/share/nvim/lazy", big, ignore=shutil.ignore_patterns(".git"), symlinks=True
    )
    (big / "AAA.txt").write_text("plain text\n")
    (big / "entry.lua").write_text(lua_module(300, "large repository"))
    for repo in (small, big):
        git(repo, "init", "-q")
        git(repo, "add", "-A")
        git(repo, "commit", "-qm", "init")
    # 300 commits on one file, then 300 changed and 200 new files on top
    history = big / "history.lua"
    rows = [f"local row_{i:04d} = 0" for i in range(3000)]
    for n in range(300):
        rows[n * 10] = f"local row_{n * 10:04d} = {n + 1}"
        history.write_text("\n".join(rows) + "\n")
        git(big, "add", "history.lua")
        git(big, "commit", "-qm", f"change {n}")
    rows[2] = "local changed = true"
    history.write_text("\n".join(rows) + "\n")
    for path in sorted((big / "snacks.nvim").rglob("*.lua"))[:100] + sorted((big / "LazyVim").rglob("*.lua"))[:200]:
        path.write_text(path.read_text() + "-- changed\n")
    for n in range(200):
        (big / f"new{n:03d}.txt").write_text("new\n")
    return small, big


# Scenarios: each returns {metric: [milliseconds or MiB]} for one run -------------------------------------------------


def start_file(run):
    ed = run("small", "mod00.lua")
    try:
        text = "local M = {} -- module 00"
        first = ed.until(lambda: ed.has(text), what="file on screen")
        colour = first if ed.coloured(text) else ed.until(lambda: ed.coloured(text), what="colours")
        return {"start_file": [(first - ed.start) * 1000], "start_colour": [(colour - ed.start) * 1000]}
    finally:
        ed.close()


def start_empty(run):
    ed = run("small")
    try:
        return {"start_dashboard": [(ed.until(lambda: ed.has("Find File"), what="dashboard") - ed.start) * 1000]}
    finally:
        ed.close()


def start_markdown(run):
    ed = run("small", "guide.md")
    try:
        return {"start_markdown": [(ed.until(lambda: ed.has("┌"), what="table border") - ed.start) * 1000]}
    finally:
        ed.close()


TYPED = [
    "local answer = compute(first, second) + handler",
    "if answer > total and answer ~= nil then return answer end",
    'print(string.format("%d of %d", answer, total)) -- done',
]


def typing(run, cwd, file, title, name):
    """Keys at the pace of fast typing and of a held key, with the language server running."""
    out = {f"{name}_key": [], f"{name}_scroll": [], f"{name}_down": []}
    ed = run(cwd, file)
    try:
        ed.until(lambda: ed.has(title), what=title)
        ed.settle(3, 60)  # language server up and idle

        for _ in range(20):
            row = ed.screen.cursor.y
            out[f"{name}_down"].append(ed.after("j", lambda: ed.screen.cursor.y == row + 1))
            ed.settle(0.03)

        def last():
            return max(map(int, re.findall(r"handler_(\d{5})", "\n".join(ed.lines()))), default=-1)

        for _ in range(40):
            before = last()
            out[f"{name}_scroll"].append(ed.after("\x04", lambda: last() > before))
            ed.settle(0.05)

        ed.send("gg")
        ed.settle()
        for text in TYPED:
            ed.send("o" + text[0])
            ed.settle()
            for n in range(2, len(text) + 1):
                typed = text[:n].rstrip()
                if text[n - 1] == " ":
                    ed.send(" ")
                else:
                    out[f"{name}_key"].append(ed.after(text[n - 1], lambda: typed in ed.cursor_line()))
                ed.settle(0.06)
            ed.send("\x1b")
            ed.settle()
        return out, ed
    except BaseException:
        ed.close()
        raise


def editing(run):
    out, ed = typing(run, "small", "mod00.lua", "module 00", "small")
    try:
        ed.send(":set nomodified\r")
        ed.settle()
        out["open_file"] = []
        for n in range(1, 20):
            out["open_file"].append(ed.after(f":e mod{n:02d}.lua\r", lambda: ed.has(f"-- module {n:02d}")))
            ed.settle(0.3)
        ed.settle(2)
        out["memory"] = [ed.memory()]
    finally:
        ed.close()
    return out


def editing_large_file(run):
    out, ed = typing(run, "small", "large.lua", "large file", "large")
    ed.close()
    return out


def editing_large_repo(run):
    out, ed = typing(run, "big", "entry.lua", "large repository", "repo")
    ed.close()
    return out


def searching(run):
    out = {}
    ed = run("big", "AAA.txt")
    try:
        ed.until(lambda: ed.has("plain text"))
        ed.ready()

        # LazyVim writes "3/1667", weld "3 of 1667", or just "1667", at the end of the field of the prompt
        count = re.compile(r"(\d+)/\d+ |● .*?(\d+)(?: of \d+)? *(?:│|$)", re.M)

        def total():
            found = count.search("\n".join(ed.lines()))
            return found and int(found[1] or found[2]) or 0

        listed = re.compile(r"│ \S \S+\.\w+ |^ +\ue0b6? *\S  \S+\.\w+ ", re.M)
        out["files_open"] = [ed.after("  ", lambda: total() > 0 and listed.search("\n".join(ed.lines())))]
        ed.settle(1)
        out["files_filter"] = [
            ed.after("snacks picker util init.lua", lambda: ed.has("snacks picker util init.lua") and 0 < total() < 100)
        ]
        ed.settle()
        ed.send("\x1b\x1b")
        ed.settle()
        ed.send(" /")
        ed.settle(1)
        out["grep"] = [ed.after("nvim_create_autocmd", lambda: total() > 400)]
        ed.settle()
        ed.send("\x1b\x1b")
        ed.settle()
        out["explorer"] = [ed.after(" e", lambda: ed.has("entry.lua"))]
    finally:
        ed.close()
    return out


def using_git(run):
    out = {}
    ed = run("big", "history.lua")
    try:
        out["git_signs"] = [(ed.until(lambda: any("▎" in line[:8] for line in ed.lines()), what="sign") - ed.start) * 1000]
        ed.ready()
        out["git_blame"] = [ed.after(" ghB", lambda: any(("┍" in line or "change 0" in line) and "local row_" in line for line in ed.lines()))]
        ed.settle(1)
        ed.send("q")
        ed.settle()
        keys, text = (" gg", "not staged") if ed.setup == "weld" else (" gn", "Untracked files")
        out["git_status"] = [ed.after(keys, lambda: ed.has(text))]
    finally:
        ed.close()
    return out


SCENARIOS = [start_file, start_empty, start_markdown, editing, editing_large_file, editing_large_repo, searching, using_git]
LABELS = {
    "start_file": "Open a file: text on screen",
    "start_colour": "Open a file: syntax colours",
    "start_dashboard": "Open without a file: dashboard",
    "start_markdown": "Open Markdown: rendered",
    "small_key": "Typing: small file",
    "large_key": "Typing: 45,000 lines",
    "repo_key": "Typing: large repository",
    "small_down": "j: small file",
    "large_down": "j: 45,000 lines",
    "repo_down": "j: large repository",
    "small_scroll": "<C-d>: small file",
    "large_scroll": "<C-d>: 45,000 lines",
    "repo_scroll": "<C-d>: large repository",
    "open_file": ":edit another file",
    "files_open": "File picker with results",
    "files_filter": "Filter the file picker",
    "grep": "Grep the whole repository",
    "explorer": "File tree",
    "git_signs": "Open a changed file: git signs",
    "git_blame": "Blame a file with 300 commits",
    "git_status": "Git status with 500 changed files",
    "memory": "Memory (MiB)",
}


def percentile(values, p):
    values = sorted(values)
    return values[min(len(values) - 1, round(p * (len(values) - 1)))]


def report(results, metrics):
    print(f"{'':32}{'LazyVim':>18}{'weld':>18}{'ratio':>9}\n{'':32}{'p50 / p95':>18}{'p50 / p95':>18}")
    for metric in metrics:
        old, new = results["lazyvim"][metric], results["weld"][metric]
        cells = [f"{statistics.median(v):.1f} / {percentile(v, 0.95):.1f}" for v in (old, new)]
        print(f"{LABELS[metric]:32}{cells[0]:>18}{cells[1]:>18}{statistics.median(old) / statistics.median(new):>8.1f}x")
    keys = [m for m in metrics if m.endswith(("_key", "_down", "_scroll"))]
    if keys:
        print(f"\n{f'Keys over {FRAME} ms, and the worst':32}{'LazyVim':>24}{'weld':>24}")
    for metric in keys:
        cells = []
        for values in (results["lazyvim"][metric], results["weld"][metric]):
            cells.append(f"{sum(v > FRAME for v in values)} of {len(values)}, {max(values):.1f} ms")
        print(f"{LABELS[metric]:32}{cells[0]:>24}{cells[1]:>24}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--rounds", type=int, default=9)
    parser.add_argument("--json", type=Path)
    parser.add_argument("--only", help="run one scenario: " + ", ".join(s.__name__ for s in SCENARIOS))
    parser.add_argument("--via", choices=["pty", "tmux"], help="default: both")
    aside = sorted((HOME / ".config").glob("nvim.before-weld-*"))
    parser.add_argument("--lazyvim", type=Path, default=aside[-1] if aside else HOME / ".config/nvim")
    args = parser.parse_args()
    if not (args.lazyvim / "lazyvim.json").exists():
        parser.error(f"{args.lazyvim} is not a LazyVim setup")
    sys.setswitchinterval(0.0002)  # the reader thread must stamp output while the screen is being parsed

    results = {via: {setup: {} for setup in SETUPS} for via in ([args.via] if args.via else ["pty", "tmux"])}
    with tempfile.TemporaryDirectory(prefix="weld-bench-", ignore_cleanup_errors=True) as name:
        tmp = Path(name)
        dirs = dict(zip(("small", "big"), corpora(tmp)))
        envs = {setup: environment(tmp, setup, args.lazyvim.resolve()) for setup in SETUPS}
        conf = tmp / "tmux.conf"
        conf.write_text(TMUX)

        for scenario in SCENARIOS:
            if args.only not in (None, scenario.__name__):
                continue
            # these take a hundred samples per run
            rounds = max(1, args.rounds // 3) if scenario.__name__.startswith("editing") else args.rounds
            for via, by_setup in results.items():
                if via == "tmux" and scenario in (start_file, start_empty, start_markdown):
                    continue  # tmux is already running when an editor starts in it
                for i in range(-1, rounds):  # the first run only warms the caches
                    order = list(SETUPS) if i % 2 else list(SETUPS)[::-1]
                    for setup in order:
                        tmux = conf if via == "tmux" else None
                        got = scenario(lambda cwd, *argv: Editor(setup, dirs[cwd], argv, envs[setup], tmux))
                        if i >= 0:
                            for metric, values in got.items():
                                by_setup[setup].setdefault(metric, []).extend(values)
                    print(f"\r{scenario.__name__} ({via}) {i + 1}/{rounds} ", end="", file=sys.stderr, flush=True)
                print(file=sys.stderr)
            if args.json:
                args.json.write_text(json.dumps(results))

    for via, by_setup in results.items():
        metrics = [m for m in LABELS if m in by_setup["weld"]]
        if metrics:
            print(f"\n== {'Inside tmux' if via == 'tmux' else 'Terminal only'} (milliseconds)")
            report(by_setup, metrics)


if __name__ == "__main__":
    main()
