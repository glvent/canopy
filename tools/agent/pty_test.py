"""End-to-end PTY test for Canopy Agent (examples/agent).

Drives the compiled agent binary through every UI path in a pseudo-terminal: the welcome
screen at full and short heights, the command palette and each of its commands, every
scenario, permission dialogs (allow, always allow, deny, Escape) and their diff previews,
stopping a run, the fallback reply, multi-line input, transcript navigation with keys and
mouse, the side panel, Ctrl+O, number keys, resizing, autoplay, --split, --record and terminal cleanup.

POSIX only, stock python3, no packages. Usually run through the launcher, which builds first:

    scripts/agent.sh test                  # every case
    scripts/agent.sh test -k dialog -v     # cases whose name contains "dialog", with screens

Or directly against a binary:

    python3 tools/agent/pty_test.py build/agent [-k NAME] [--list] [--jobs N] [-v]
"""
import argparse
import codecs
import concurrent.futures
import fcntl
import json
import os
import pty
import re
import select
import signal
import struct
import subprocess
import tempfile
import sys
import termios
import threading
import time
import traceback
import unicodedata

COLS, ROWS = 100, 32
WIDE = 120  # Wide enough for the side panel, which needs 110 columns.
RECORD_DIR = tempfile.mkdtemp(prefix="canopy-agent-record-")
RECORD_PATH = os.path.join(RECORD_DIR, "session.cast")
RUN_TIMEOUT = 40  # Seconds a scripted run may take; most finish in 8 to 20.

KEYS = {
    "enter": b"\r", "tab": b"\t", "esc": b"\x1b", "space": b" ", "backspace": b"\x7f",
    "alt+enter": b"\x1b\r", "ctrl+c": b"\x03", "ctrl+p": b"\x10",
    "ctrl+b": b"\x02", "ctrl+o": b"\x0f",
    "up": b"\x1b[A", "down": b"\x1b[B", "right": b"\x1b[C", "left": b"\x1b[D",
    "home": b"\x1b[H", "end": b"\x1b[F", "pageup": b"\x1b[5~", "pagedown": b"\x1b[6~",
}

# Environment variables that change colors in the agent. The test removes them so every run
# draws the same plain xterm screen.
STYLE_VARIABLES = ("TERM_PROGRAM", "TERM_PROGRAM_VERSION", "KITTY_WINDOW_ID", "COLORTERM",
                   "WT_SESSION", "NO_COLOR", "FORCE_COLOR")
CHIPS = ("Fix the failing duration test", "Add a --json flag to the CLI",
         "Explain how this project is organized", "Refactor config loading into one place",
         "Find every TODO in the codebase", "Profile and speed up GET /timers",
         "Why is CI failing on Windows?", "Add rate limiting to the API",
         "Summarize what changed since v1.2")  # One numbered welcome row for each scenario.
TOKENS = r"\d+(\.\d+)?k? tokens"  # Token counts, such as "6.2k tokens".
CLEANUP = (b"\x1b[?1049l", b"\x1b[?1006l", b"\x1b[?1003l", b"\x1b[?25h", b"\x1b[?2004l")

CSI = re.compile(rb"\x1b\[([0-9;:?<>=]*)[ -/]*([@-~])")
STRING_ESCAPE = re.compile(rb"\x1b[\]P_^X](.*?)(\x07|\x1b\\)", re.S)


def cell_width(char):
    if unicodedata.combining(char) or char in "​‌‍︎️":
        return 0
    return 2 if unicodedata.east_asian_width(char) in ("W", "F") else 1


class Terminal:
    """A small screen model fed incrementally: enough of VT100 for Canopy's output.

    A wide glyph fills two cells; the second holds "" so rows read as plain text."""

    def __init__(self, cols, rows):
        self.cols, self.rows = cols, rows
        self.x = self.y = 0
        self.cells = self.blank()
        self.pending = b""
        self.decoder = codecs.getincrementaldecoder("utf-8")("replace")

    def blank(self):
        return [[" "] * self.cols for _ in range(self.rows)]

    def resize(self, cols, rows):
        old = self.cells
        self.cols, self.rows = cols, rows
        self.cells = self.blank()
        for y in range(min(rows, len(old))):
            for x in range(min(cols, len(old[y]))):
                self.cells[y][x] = old[y][x]
        self.x, self.y = min(self.x, cols - 1), min(self.y, rows - 1)

    def feed(self, data):
        data = self.pending + data
        self.pending = b""
        index = 0
        while index < len(data):
            escape = data.find(b"\x1b", index)
            if escape < 0:
                self.text(self.decoder.decode(data[index:]))
                return
            if escape > index:
                self.text(self.decoder.decode(data[index:escape]))
            index = self.escape(data, escape)
            if index < 0:  # An escape split across reads: keep it for the next one.
                self.pending = data[escape:]
                return

    def escape(self, data, start):
        """Applies the escape sequence at `start`; returns the index after it, or -1 if cut."""
        if start + 1 >= len(data):
            return -1
        kind = data[start + 1:start + 2]
        if kind == b"[":
            match = CSI.match(data, start)
            if not match:
                return -1 if len(data) - start < 64 else start + 2
            self.csi(match.group(1).decode(), match.group(2).decode())
            return match.end()
        if kind in (b"]", b"P", b"_", b"^", b"X"):
            match = STRING_ESCAPE.match(data, start)
            return match.end() if match else -1
        if kind in (b"(", b")", b"#", b"%"):
            return start + 3 if start + 2 < len(data) else -1
        return start + 2  # ESC 7, ESC 8, ESC =, ESC > and the like change nothing drawn.

    def csi(self, args, command):
        private = args.startswith("?")
        values = [int(v) if v.isdigit() else 0 for v in args.lstrip("?<>=").split(";")]
        first = values[0] if values else 0
        if command in "Hf":
            row = values[0] if values and values[0] else 1
            col = values[1] if len(values) > 1 and values[1] else 1
            self.y, self.x = min(row, self.rows) - 1, min(col, self.cols) - 1
        elif command == "J":
            if first == 0:
                self.erase(self.y, self.x, self.cols)
                for y in range(self.y + 1, self.rows):
                    self.erase(y, 0, self.cols)
            elif first == 1:
                for y in range(self.y):
                    self.erase(y, 0, self.cols)
                self.erase(self.y, 0, self.x + 1)
            else:
                self.cells = self.blank()
        elif command == "K":
            start, end = {0: (self.x, self.cols), 1: (0, self.x + 1)}.get(first, (0, self.cols))
            self.erase(self.y, start, end)
        elif command == "X":
            self.erase(self.y, self.x, self.x + max(1, first))
        elif command == "G":
            self.x = min(max(1, first), self.cols) - 1
        elif command == "d":
            self.y = min(max(1, first), self.rows) - 1
        elif command in "ABCD":
            step = max(1, first)
            if command == "A":
                self.y = max(0, self.y - step)
            elif command == "B":
                self.y = min(self.rows - 1, self.y + step)
            elif command == "C":
                self.x = min(self.cols - 1, self.x + step)
            else:
                self.x = max(0, self.x - step)
        elif private and command == "h" and 1049 in values:
            self.cells = self.blank()

    def erase(self, y, start, end):
        if 0 <= y < self.rows:
            for x in range(max(0, start), min(end, self.cols)):
                self.cells[y][x] = " "

    def text(self, text):
        for char in text:
            if char == "\r":
                self.x = 0
            elif char == "\n":
                self.y = min(self.rows - 1, self.y + 1)
            elif char == "\b":
                self.x = max(0, self.x - 1)
            elif char < " " or char == "\x7f":
                continue
            else:
                width = cell_width(char)
                if width == 0:
                    if self.x > 0 and 0 <= self.y < self.rows:
                        self.cells[self.y][self.x - 1] += char
                    continue
                if self.x + width > self.cols or not 0 <= self.y < self.rows:
                    continue
                self.cells[self.y][self.x] = char
                if width == 2:
                    self.cells[self.y][self.x + 1] = ""
                self.x += width

    def lines(self):
        return ["".join(row).rstrip() for row in self.cells]

    def find(self, text, last=False):
        """The 1-based (column, row) of the first cell of `text`, or None.

        The topmost match wins, or the bottommost with `last`."""
        rows = list(enumerate(self.cells))
        for y, row in reversed(rows) if last else rows:
            joined, starts = "", []
            for x, cell in enumerate(row):
                starts.extend([x] * len(cell))
                joined += cell
            index = joined.find(text)
            if index >= 0:
                return starts[index] + 1, y + 1
        return None


class Failure(AssertionError):
    pass


class App:
    """One agent process in its own pseudo-terminal."""

    def __init__(self, binary, args=(), cols=COLS, rows=ROWS):
        self.term = Terminal(cols, rows)
        self.split = "--split" in args
        self.raw = bytearray()
        self.master, self.slave = pty.openpty()
        self.size(cols, rows)
        self.original = termios.tcgetattr(self.slave)
        env = {k: v for k, v in os.environ.items() if k not in STYLE_VARIABLES}
        env["TERM"] = "xterm-256color"
        self.child = subprocess.Popen([binary, *args], stdin=self.slave, stdout=self.slave,
                                      stderr=self.slave, env=env, start_new_session=True)
        self.exit_checked = False

    def ready(self):
        """Waits for the first full frame, so the terminal is in raw mode before any input."""
        self.expect("◆ canopy", timeout=10)
        self.pump(0.2)

    def size(self, cols, rows):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    # Output.

    def pump(self, duration=0.05):
        end = time.monotonic() + duration
        while True:
            left = end - time.monotonic()
            if left <= 0:
                return
            if not select.select([self.master], [], [], min(left, 0.02))[0]:
                continue
            try:
                chunk = os.read(self.master, 65536)
            except OSError:  # The child exited and closed its side.
                time.sleep(min(left, 0.02))
                continue
            if b"\x1b[6n" in self.raw[-8:] + chunk:
                os.write(self.master, b"\x1b[1;1R")
            self.raw += chunk
            self.term.feed(chunk)

    def screen(self):
        return "\n".join(self.term.lines())

    def find(self, text, last=False):
        return self.term.find(text, last)

    def has(self, text):
        return self.find(text) is not None

    def fail(self, message):
        raise Failure(message)

    def expect(self, *texts, timeout=5):
        """Waits until every text shows; returns the position of the first."""
        end = time.monotonic() + timeout
        while True:
            self.pump()
            if all(self.has(text) for text in texts):
                return self.find(texts[0])
            if time.monotonic() > end:
                missing = [text for text in texts if not self.has(text)]
                self.fail(f"timed out after {timeout}s waiting for {missing}")
            if self.child.poll() is not None:
                self.fail(f"the agent exited with {self.child.returncode} while waiting for {texts}")

    def settle(self, text, last=False, quiet=0.3, timeout=5):
        """Waits until `text` has stayed at one position for `quiet` seconds."""
        end = time.monotonic() + timeout
        position, since = self.find(text, last), time.monotonic()
        while True:
            self.pump()
            now, current = time.monotonic(), self.find(text, last)
            if current != position:
                position, since = current, now
            elif position is not None and now - since >= quiet:
                return position
            if now > end:
                self.fail(f"{text!r} kept moving or was missing for {timeout}s")

    def expect_gone(self, *texts, timeout=5):
        end = time.monotonic() + timeout
        while True:
            self.pump()
            if not any(self.has(text) for text in texts):
                return
            if time.monotonic() > end:
                shown = [text for text in texts if self.has(text)]
                self.fail(f"still showing {shown} after {timeout}s")

    def expect_line(self, pattern, timeout=5):
        """Waits for a screen row matching the regular expression; returns the match."""
        end = time.monotonic() + timeout
        regex = re.compile(pattern)
        while True:
            self.pump()
            for line in self.term.lines():
                match = regex.search(line)
                if match:
                    return match
            if time.monotonic() > end:
                self.fail(f"timed out after {timeout}s waiting for a row matching {pattern!r}")

    def absent_line(self, pattern):
        """Asserts that no screen row matches the regular expression right now."""
        self.pump(0.1)
        regex = re.compile(pattern)
        for line in self.term.lines():
            if regex.search(line):
                self.fail(f"unexpected row matching {pattern!r}: {line.strip()!r}")

    def absent(self, *texts):
        """Asserts that none of `texts` shows right now."""
        self.pump(0.1)
        shown = [text for text in texts if self.has(text)]
        if shown:
            self.fail(f"unexpectedly showing {shown}")

    def idle(self, duration=0.6):
        """Asserts that the agent draws nothing for `duration` seconds."""
        self.pump(0.4)
        before = len(self.raw)
        self.pump(duration)
        if len(self.raw) != before:
            self.fail(f"expected an idle screen, got {len(self.raw) - before} bytes of output")

    # Input.

    def send(self, data):
        os.write(self.master, data)
        self.pump(0.15)

    def key(self, *names):
        for name in names:
            self.send(KEYS[name])
            if name == "esc":
                self.pump(0.15)  # A lone Escape needs a pause, or the next key reads as Alt.

    def type(self, text):
        self.send(text.encode())

    def mouse(self, col, row, button=0):
        self.send(b"\x1b[<%d;%d;%dM" % (button, col, row))
        if button < 64:  # Wheel notches have no release.
            self.send(b"\x1b[<%d;%d;%dm" % (button, col, row))

    def click(self, text, offset=0, last=False):
        position = self.find(text, last)
        if position is None:
            self.fail(f"nothing to click: {text!r} is not on screen")
        self.mouse(position[0] + offset, position[1])

    def wheel(self, text, down=True, notches=1):
        col, row = self.find(text) or self.fail(f"nothing to scroll: {text!r} is not on screen")
        for _ in range(notches):
            self.mouse(col, row, 65 if down else 64)

    def resize(self, cols, rows):
        self.size(cols, rows)
        self.term.resize(cols, rows)
        # The agent runs in its own session without a controlling terminal, so the kernel
        # does not signal it on a resize: send SIGWINCH the way a terminal emulator would.
        self.child.send_signal(signal.SIGWINCH)
        self.pump(0.3)

    # Scripted runs.

    def palette(self, query):
        """Runs the first palette command matching `query`."""
        self.key("ctrl+p")
        self.expect("Search commands")
        self.type(query)
        self.pump(0.1)
        self.key("enter")
        self.expect_gone("Search commands")

    def approve(self, title, button="Allow"):
        """Waits for the permission dialog `title` and answers it with a click on `button`."""
        self.expect(title, timeout=RUN_TIMEOUT)
        self.expect("Always allow")
        # The dialog grows from its center for 200 ms, so its button row moves until the reveal
        # ends. A click sent while it moves can reach a frame where the button has moved on.
        self.settle(button, last=True)
        self.click(button, last=True)  # The buttons sit below the body text.
        self.expect_gone(title)

    def finished(self, timeout=RUN_TIMEOUT):
        """Waits for the run to end: the summary line and the Ready badge."""
        self.expect("Worked for", "● Ready", timeout=timeout)

    # Exit.

    def check_exit(self, timeout=3, status=0):
        """Asserts a clean exit: the status, terminal modes restored, cleanup sequences sent."""
        end = time.monotonic() + timeout
        while self.child.poll() is None and time.monotonic() < end:
            self.pump()
        if self.child.poll() is None:
            self.fail("the agent did not exit")
        self.pump(0.1)
        self.exit_checked = True
        if self.child.returncode != status:
            self.fail(f"the agent exited with status {self.child.returncode}, not {status}")
        self.check_restored()

    def check_restored(self):
        """Asserts the terminal modes are the original ones and the cleanup sequences came."""
        restored = termios.tcgetattr(self.slave)
        for value in (self.original, restored):
            value[3] &= ~getattr(termios, "PENDIN", 0)
        if restored != self.original:
            self.fail("terminal modes were not restored")
        tail = bytes(self.raw[-400:])
        required = CLEANUP[1:] if self.split else CLEANUP
        missing = [sequence for sequence in required if sequence not in tail]
        if missing:
            self.fail(f"missing cleanup sequences at exit: {missing}")

    def quit(self):
        self.key("ctrl+c")
        self.check_exit()

    def close(self):
        if self.child.poll() is None:
            self.child.kill()
            self.child.wait()
        os.close(self.master)
        os.close(self.slave)


# Cases. Each runs in a fresh agent; the runner quits it with Ctrl+C and checks cleanup
# unless the case ended the process itself.

CASES = []


def case(*args, cols=COLS, rows=ROWS):
    def register(function):
        doc = (function.__doc__ or "").strip()
        CASES.append((function.__name__, doc, list(args), cols, rows, function))
        return function
    return register


@case()
def welcome(app):
    """Welcome screen, numbered scenarios, idle header and status row; q in the prompt types."""
    app.expect("Canopy Agent")
    app.absent("A scripted coding agent", "~/timer-service", "esc to stop")
    app.expect(*CHIPS)
    app.expect("1  Fix the failing duration test", "9  Summarize what changed since v1.2")
    app.expect("◆ canopy", "New session", "canopy-large")
    app.expect("● Ready", "ctrl+p commands",
               "Ask the agent to fix, build or explain something")
    app.absent("No plan yet", "Worked for", "auto-approve")  # The side panel starts hidden.
    app.absent_line(TOKENS)
    app.key("tab")  # Nothing to select yet, so focus stays on the prompt.
    app.absent("esc back")
    app.type("q")
    app.expect("alt+enter new line")
    if app.child.poll() is not None:
        app.fail("q in the prompt quit the agent")
    app.key("backspace")
    app.expect_gone("alt+enter new line")


@case(rows=16)
def welcome_short(app):
    """A short terminal folds the scenarios that do not fit."""
    app.expect("Fix the failing duration test", "more · ctrl+p")
    app.absent("Summarize what changed since v1.2")


@case("--reduced-motion")
def reduced_motion(app):
    """--reduced-motion stops the welcome shimmer, so the screen goes idle."""
    app.expect("Fix the failing duration test")
    app.idle()
    app.palette("motion")
    app.expect("Reduced motion off")


@case()
def number_key(app):
    """A digit in the empty prompt runs that scenario; with text in the prompt it types."""
    app.type("x3")
    app.expect("x3")
    app.absent("Explain the architecture")
    app.key("backspace", "backspace")
    app.expect_gone("x3")
    app.type("1")
    app.expect("Fix duration parsing")
    app.expect("Allow shell command?", timeout=RUN_TIMEOUT)


@case(cols=WIDE)
def palette(app):
    """Palette search, Escape and outside clicks, and each settings command."""
    app.key("ctrl+p")
    app.expect("Commands", "Search commands", "New session", "Run: Fix duration parsing",
               "Run: Draft release notes")  # The settings commands sit below the fold.
    app.type("model")
    app.expect("Switch model")
    app.expect_gone("Run: Fix duration parsing", "Run: Draft release notes")
    app.key("enter")
    app.expect("Model: canopy-swift")
    app.expect("canopy-swift")
    app.key("ctrl+p")
    app.expect("Search commands")
    app.key("esc")
    app.expect_gone("Search commands")
    app.key("ctrl+p")
    app.expect("Search commands")
    app.mouse(2, ROWS - 2)  # A click outside the palette dismisses it.
    app.expect_gone("Search commands")
    app.palette("model")
    app.expect("Model: canopy-mini")
    app.palette("model")
    app.expect("Model: canopy-large")

    app.key("ctrl+p")
    app.type("accent")
    app.expect("Cycle accent color", "Slate")
    app.key("enter")
    app.key("ctrl+p")
    app.type("accent")
    app.expect("Sage")
    app.key("esc")

    app.palette("auto-approve")
    app.expect("Auto-approve on")
    app.expect("auto-approve", timeout=5)  # The status item shows once the toast ends.
    app.key("ctrl+p")
    app.type("auto-approve")
    app.expect_line(r"Toggle auto-approve\s+on")
    app.key("enter")
    app.expect("Auto-approve off")
    app.expect_gone("auto-approve", timeout=5)

    app.palette("side panel")
    app.expect("No plan yet", "Context", "No changes yet")
    app.palette("side panel")
    app.expect_gone("No plan yet")

    app.palette("reduced motion")
    app.expect("Reduced motion on")
    app.idle()


@case()
def palette_quit(app):
    """The palette's Quit command exits cleanly."""
    app.expect("Fix the failing duration test")
    app.palette("quit")
    app.check_exit()


@case(cols=WIDE)
def side_panel(app):
    """Ctrl+B toggles the side panel; a narrow terminal refuses it with a message."""
    app.key("ctrl+b")
    app.expect("Plan", "No plan yet", "Context", "Files", "No changes yet")
    app.key("ctrl+b")
    app.expect_gone("No plan yet")
    app.resize(100, ROWS)
    app.key("ctrl+b")
    app.expect("The side panel needs a terminal 110 columns wide")
    app.absent("No plan yet")
    app.resize(WIDE, ROWS)
    app.expect("No plan yet")  # The panel was turned on, so it shows once there is room.


@case()
def dialog_blocks_keys(app):
    """While a permission dialog is open, Ctrl+P, Ctrl+B and Ctrl+O do nothing."""
    app.palette("Run: Fix")
    app.expect("Allow shell command?", timeout=RUN_TIMEOUT)
    app.key("ctrl+p", "ctrl+b", "ctrl+o")
    app.pump(0.3)
    app.absent("Search commands", "No plan yet", "Context")
    app.expect("Allow shell command?")
    app.key("enter")
    app.expect_gone("Allow shell command?")


@case(cols=WIDE)
def scenario_fix(app):
    """Run: Fix duration parsing, approving each of its three dialogs and their previews."""
    app.key("ctrl+b")
    app.palette("Run: Fix")
    app.expect("Fix the failing duration test", "Fix duration parsing")
    app.expect("esc stop", "Type your next message")
    app.expect("Allow shell command?", "$ nimble test", "in ~/timer-service",
               timeout=RUN_TIMEOUT)
    app.expect("? Awaiting approval", "Waiting for your approval")
    app.key("enter")  # Enter means Allow.
    app.expect("Allow edit?", "src/duration.nim", "+2 -2 lines", timeout=RUN_TIMEOUT)
    app.expect("- of 'h': return value * 3600", "+ of 'h': total += value * 3600; value = 0")
    app.absent("more changed lines")  # All four changed lines fit in the preview.
    app.key("enter")
    app.expect("[FAILED] parses mixed units")  # The failed test run starts expanded.
    app.expect("Allow shell command?", timeout=RUN_TIMEOUT)
    app.key("enter")
    app.finished()
    app.expect("All 13 tests pass", "6 tools", "13 passed", "plan 3/3", "% context")
    app.expect_line(r"Plan\s+3/3")
    app.expect_line(r"Files\s+1")
    app.expect_line(TOKENS)
    app.expect("ctrl+p commands")


@case()
def scenario_json(app):
    """Run: Add a --json flag; Always allow turns on auto-approve for the rest."""
    app.palette("Run: Add")
    app.expect("Add a --json flag to the CLI")
    app.approve("Allow edit?", "Always allow")
    app.expect("auto-approve")
    app.finished()
    app.absent("Allow shell command?")
    app.expect("Added", "5 tools", "README.md", "src/cli.nim", "tests/test_cli.nim")
    app.expect("auto-approve")


@case()
def scenario_explain(app):
    """A welcome row starts Explain the architecture, which needs no approval."""
    app.expect("Explain how this project is organized")
    app.click("Explain how this project is organized")
    app.expect("Explain the architecture")
    app.finished()
    app.expect("two front ends", "3 tools", "6 files", "plan 3/3")
    app.absent("Allow shell command?", "Allow edit?")


@case(cols=WIDE)
def scenario_refactor(app):
    """A typed prompt matches Refactor config loading; auto-approve skips every dialog."""
    app.palette("auto-approve")
    app.key("ctrl+b")
    app.type("Please refactor the config")
    app.key("enter")
    app.expect("Refactor config loading")
    app.finished()
    app.expect("Config now loads in", "5 tools", "src/config.nim")
    app.expect_line(r"Files\s+3")


@case()
def scenario_todo(app):
    """Find every TODO: a long search output that clips, then Ctrl+O expands and collapses."""
    app.type("Find every TODO in the codebase")
    app.key("enter")
    app.expect("Triage TODO comments")
    app.finished()
    app.expect("Found 20 TODO comments", "20 matches")
    app.absent("more lines")
    app.key("ctrl+o")
    app.expect("… 8 more lines", "src/server.nim:47")
    app.key("ctrl+o")
    app.expect_gone("… 8 more lines")
    app.palette("Expand or collapse")
    app.expect("… 8 more lines")
    app.palette("Expand or collapse")
    app.expect_gone("… 8 more lines")
    app.key("tab")
    app.expect("enter expand")
    app.key("up")  # Focus selects the thought, the last entry that expands.
    app.key("enter")
    app.expect("… 8 more lines")


@case(cols=WIDE)
def scenario_perf(app):
    """Run: Speed up GET /timers with auto-approve: two benchmarks around two edits."""
    app.palette("auto-approve")
    app.key("ctrl+b")
    app.palette("Run: Speed")
    app.expect("Profile and speed up GET /timers", "Speed up GET /timers")
    app.finished()
    app.absent("Allow shell command?", "Allow edit?")
    app.expect("20 times faster", "5 tools", "p99 15.2ms", "src/store.nim",
               "p99 latency: 412.8ms before, 15.2ms after")
    app.expect_line(r"Files\s+2")
    app.expect_line(r"Plan\s+3/3")


@case(cols=WIDE)
def scenario_ci(app):
    """A welcome row matches its scenario exactly; a failed log that needs no approval."""
    app.key("ctrl+b")
    app.click("Why is CI failing on Windows?")
    app.expect("Debug the Windows CI")
    app.expect("gh run view 4182", "windows-latest failed", timeout=RUN_TIMEOUT)
    app.absent("Allow shell command?")  # Reading the CI log is not risky.
    app.expect("path: /tmp/timers.db [DbError]")  # The failed output starts expanded.
    app.approve("Allow edit?")
    app.approve("Allow shell command?")
    app.finished()
    app.expect("CI failed on Windows because", "5 tools", "13 passed")
    app.expect_line(r"Files\s+1")


@case(cols=WIDE)
def scenario_ratelimit(app):
    """Run: Rate-limit the API: a new-file dialog previews the file, then Always allow."""
    app.key("ctrl+b")
    app.palette("Run: Rate")
    app.expect("Add rate limiting to the API")
    app.expect("Allow new file?", "src/ratelimit.nim",
               timeout=RUN_TIMEOUT)
    app.expect("+ import std/[tables, times]", "more changed lines")
    app.absent("lines lines")
    app.approve("Allow new file?", "Always allow")
    app.finished()
    app.absent("Allow edit?", "Allow shell command?")
    app.expect("token bucket", "429", "5 tools", "15 passed", "tests/test_ratelimit.nim")
    app.expect_line(r"Files\s+3")


@case(cols=WIDE)
def scenario_release(app):
    """Run: Draft release notes: git commands run unasked, only the CHANGELOG edit asks."""
    app.key("ctrl+b")
    app.palette("Run: Draft")
    app.expect("Summarize what changed since v1.2")
    app.expect("Allow edit?", "CHANGELOG.md", timeout=RUN_TIMEOUT)
    app.expect("9 commits", "11 files")
    app.absent("Allow shell command?")
    app.key("enter")
    app.finished()
    app.expect("Drafted", "3 tools")
    app.expect_line(r"Files\s+1")


@case(cols=WIDE)
def deny(app):
    """Deny with a click: the tool is skipped, the run ends and the plan resets."""
    app.key("ctrl+b")
    app.palette("Run: Fix")
    app.approve("Allow shell command?", "Deny")
    app.expect("Denied", "Understood, I won't run", "nimble test")
    app.expect("● Ready")
    app.expect_line(r"Plan\s+0/3")


@case()
def deny_escape(app):
    """Escape in a permission dialog denies."""
    app.palette("Run: Add")
    app.expect("Allow edit?", timeout=RUN_TIMEOUT)
    app.key("esc")
    app.expect_gone("Allow edit?")
    app.expect("Denied", "Understood, I won't")
    app.expect("● Ready")


@case()
def stop(app):
    """Typing while busy, the busy toast, then Escape stops the run."""
    app.palette("Run: Explain")
    app.expect("Running tool", timeout=RUN_TIMEOUT)
    app.expect("esc stop", "Type your next message")
    app.type("next please")
    app.key("enter")
    app.expect("The agent is busy. Press Esc to stop it first.")
    app.expect("next please")  # The prompt keeps the text it could not send.
    app.key("esc")
    app.expect("Interrupted. What should I do instead?", "● Ready")
    app.expect_gone("esc stop")


@case()
def fallback(app):
    """Unmatched multi-line prompt gets the scripted-demo reply."""
    app.type("Write a haiku")
    app.key("alt+enter")
    app.type("about pine trees")
    app.expect("Write a haiku", "about pine trees")
    if app.find("Write a haiku")[1] == app.find("about pine trees")[1]:
        app.fail("alt+enter did not start a new line")
    app.key("enter")
    app.expect("Scripted demo")
    app.finished()
    app.expect("This harness replays", "Find every TODO in the codebase",
               "Add rate limiting to the API", "Run:")


@case()
def transcript(app):
    """Keyboard and mouse in the transcript: select, toggle, scroll, back, quit with q."""
    app.palette("Run: Explain")
    app.finished()
    app.key("tab")
    app.expect("enter expand", "esc back")
    app.key("enter")  # Focus selects the thought, the last entry that expands.
    app.expect("Two entry points share")
    app.key("space")
    app.expect_gone("Two entry points share")
    app.key("up")  # The router read.
    app.key("space")
    app.expect("initRouter")
    app.key("enter")
    app.expect_gone("initRouter")
    app.click("src/server.nim")  # A click on a header selects and toggles it.
    app.expect("newAsyncHttpServer")
    app.key("space")  # The server read is selected now, so Space collapses it.
    app.expect_gone("newAsyncHttpServer")
    app.click("src/router.nim")
    app.expect("initRouter")

    app.palette("Expand or collapse")  # Focus returns to the transcript when the palette closes.
    app.expect("initRouter", "Two entry points share", "esc back")
    app.key("home")
    app.expect("Explain how this project is organized", "src/store.nim")
    app.key("end")
    app.expect("Worked for")
    app.key("pageup")
    app.expect_gone("Worked for")
    app.key("pagedown")
    app.expect("Worked for")
    app.wheel("Worked for", down=False, notches=8)
    app.expect_gone("Worked for")
    app.wheel("◆ canopy", down=True, notches=1)  # Outside the transcript: ignored.
    app.absent("Worked for")
    for _ in range(8):  # Wheel down over the middle of the transcript.
        app.mouse(20, ROWS // 2, 65)
    app.expect("Worked for")

    app.key("esc")  # Back to the prompt.
    app.expect_gone("esc back")
    app.expect("ctrl+p commands")
    app.type("q")
    app.expect("alt+enter new line")
    app.key("backspace", "tab")
    app.expect("esc back")
    app.type("q")
    app.check_exit()


@case(cols=WIDE)
def resize(app):
    """Narrow terminals hide the side panel and trim the status row; wide ones bring it back."""
    app.palette("Run: Explain")
    app.finished()
    app.key("ctrl+b")
    app.expect("Context", "plan 3/3")
    app.resize(80, 24)
    app.expect_gone("Context")
    app.expect("plan 3/3", "Worked for")
    app.resize(12, 5)
    app.pump(0.3)
    if app.child.poll() is not None:
        app.fail("the agent exited in a 12x5 terminal")
    app.resize(WIDE, ROWS)
    app.expect("Context", "Worked for", "plan 3/3")


@case("--autoplay")
def autoplay(app):
    """--autoplay starts the first scenario; Ctrl+C during its dialog still exits cleanly."""
    app.expect("Fix the failing duration test", "Fix duration parsing")
    app.expect("Allow shell command?", "$ nimble test", timeout=RUN_TIMEOUT)
    app.expect("Allow", "Always allow", "Deny")
    app.quit()


@case("--split", "--reduced-motion")
def split_footer(app):
    """Commit history on the main screen, then exit while a permission dialog is open."""
    app.type("1")
    app.expect("Allow shell command?", timeout=RUN_TIMEOUT)
    app.quit()
    if b"\x1b[?1049h" in app.raw or b"\x1b[?1049l" in app.raw:
        app.fail("split view switched to the alternate screen")
    if not re.search(rb"\x1b\[1;20r\x1b\[\d+S\x1b\[r", app.raw):
        app.fail("split view did not scroll and reset the 20-row history region")
    if b"Fix the failing duration test" not in app.raw:
        app.fail("the prompt was not written to history")


@case("--record", RECORD_PATH)
def record(app):
    """--record writes the session as an asciicast once the agent quits."""
    app.type("hello")
    app.expect("hello")
    app.quit()
    with open(RECORD_PATH, encoding="utf-8") as cast:
        lines = cast.read().splitlines()
    header = json.loads(lines[0])
    if header.get("version") != 2 or header.get("width") != COLS or header.get("height") != ROWS:
        app.fail(f"unexpected asciicast header: {lines[0]}")
    output = "".join(event[2] for event in map(json.loads, lines[1:]) if event[1] == "o")
    inputs = "".join(event[2] for event in map(json.loads, lines[1:]) if event[1] == "i")
    if "◆ canopy" not in output or "Ready" not in output:
        app.fail("the asciicast output lacks the welcome screen")
    if "hello" not in inputs:
        app.fail(f"the asciicast input lacks the typed keys: {inputs!r}")


@case()
def new_session(app):
    """New session clears the transcript but keeps the model and auto-approve."""
    app.palette("model")
    app.palette("auto-approve")
    app.type("Explain how this project is organized")
    app.key("enter")
    app.finished()
    app.palette("New session")
    app.expect("Fix the failing duration test", "New session", "ctrl+p commands")
    app.absent("Worked for", "plan 3/3")
    app.absent_line(TOKENS)
    app.expect("canopy-swift", "auto-approve")
    app.expect("Ask the agent")  # The prompt has focus again.
    app.type("q")
    app.expect("alt+enter new line")


@case()
def sigterm(app):
    """SIGTERM restores the terminal, then ends the process with the signal's default action."""
    app.child.send_signal(signal.SIGTERM)
    app.check_exit(status=-signal.SIGTERM)


@case()
def sighup(app):
    """SIGHUP, as from a closed terminal window, restores the terminal before the process ends."""
    app.child.send_signal(signal.SIGHUP)
    app.check_exit(status=-signal.SIGHUP)


@case()
def suspend(app):
    """SIGTSTP gives the terminal back and stops; SIGCONT takes it again and repaints."""
    app.type("draft")
    app.expect("draft")
    app.child.send_signal(signal.SIGTSTP)
    end = time.monotonic() + 3
    while time.monotonic() < end:
        app.pump()
        if all(sequence in bytes(app.raw[-400:]) for sequence in CLEANUP):
            break
    app.check_restored()
    app.pump(0.2)
    if app.child.poll() is not None:
        app.fail("the agent exited on SIGTSTP")
    mark = len(app.raw)
    app.term.cells = app.term.blank()
    app.child.send_signal(signal.SIGCONT)
    app.expect("◆ canopy", "draft")
    if b"\x1b[?1049h" not in bytes(app.raw[mark:]):
        app.fail("the alternate screen was not entered again after SIGCONT")
    app.type("!")
    app.expect("draft!")


# Runner.

def run_case(binary, entry, verbose):
    name, doc, args, cols, rows, function = entry
    started = time.monotonic()
    app = App(binary, args, cols, rows)
    try:
        app.ready()
        function(app)
        if not app.exit_checked:
            app.quit()
        return name, doc, None, time.monotonic() - started
    except Exception as error:
        detail = error.args[0] if isinstance(error, Failure) else traceback.format_exc()
        screen = app.screen()
        border = "─" * app.term.cols
        report = f"{detail}\n┌{border}┐\n" + "\n".join(
            f"│{line.ljust(app.term.cols)[:app.term.cols]}│" for line in screen.splitlines()
        ) + f"\n└{border}┘"
        return name, doc, report, time.monotonic() - started
    finally:
        if verbose and app.child.poll() is None:
            print(f"--- {name}\n{app.screen()}", flush=True)
        app.close()


def main():
    parser = argparse.ArgumentParser(description=(__doc__ or "").splitlines()[0])
    parser.add_argument("binary", help="the compiled agent, such as build/agent")
    parser.add_argument("-k", dest="filter", action="append", default=[],
                        help="run only cases whose name contains this text (repeatable)")
    parser.add_argument("--list", action="store_true", help="list the cases and exit")
    parser.add_argument("--jobs", "-j", type=int, default=min(4, os.cpu_count() or 1),
                        help="cases to run at once (default: up to 4)")
    parser.add_argument("-v", "--verbose", action="store_true",
                        help="print each case's final screen")
    options = parser.parse_args()

    selected = [entry for entry in CASES
                if not options.filter or any(text in entry[0] for text in options.filter)]
    if options.list:
        for name, doc, *_ in CASES:
            print(f"{name:20} {doc}")
        return 0
    if not selected:
        print(f"no case matches {options.filter}", file=sys.stderr)
        return 2
    binary = os.path.abspath(options.binary)
    if not os.access(binary, os.X_OK):
        print(f"not an executable: {binary}", file=sys.stderr)
        return 2

    lock = threading.Lock()
    failed = []
    started = time.monotonic()
    with concurrent.futures.ThreadPoolExecutor(max(1, options.jobs)) as pool:
        futures = [pool.submit(run_case, binary, entry, options.verbose) for entry in selected]
        for future in concurrent.futures.as_completed(futures):
            name, doc, report, seconds = future.result()
            with lock:
                if report is None:
                    print(f"PASS {name:18} {seconds:5.1f}s  {doc}", flush=True)
                else:
                    failed.append(name)
                    print(f"FAIL {name:18} {seconds:5.1f}s  {doc}\n{report}", flush=True)
    total = time.monotonic() - started
    passed = len(selected) - len(failed)
    print(f"\n{passed} passed, {len(failed)} failed in {total:.1f}s"
          + (f": {', '.join(sorted(failed))}" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
