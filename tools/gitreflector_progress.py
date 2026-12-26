"""Shows that a Python command is still going, and what it is busy with: one line with a
spinner under its output, like tools/progress.sh does for the shell scripts.

    import gitreflector_progress as spin

    with spin.spinner("Reading the mirrors"):      from here to the end of the block:
        ...                                          ⠹ Reading the mirrors: 12 of 80, 42s
        spin.step("Reading the mirrors: 12 of 80")   what the line says now
        for x in spin.track(items, len(items), "Reading the mirrors"): ...   counts by itself
        with spin.paused(): ...    no line: before a question, or a command that prints by itself

print() works as usual meanwhile: the line is cleared first, and drawn again under it. The
line only shows once nothing was printed for half a second, so quick commands don't flash.
Nothing is drawn, and all of this does nothing, when the output isn't a terminal (the hourly
jobs, a file, a pipe).

Installed to /usr/local/lib/gitreflector/, where the commands in bin/ find it. Standard
library only.
"""
import contextlib
import os
import shutil
import sys
import threading
import time

QUIET = 0.5    # seconds without output before the line shows
EVERY = 0.1    # seconds between two frames

_lock = threading.RLock()
_line = None   # the _Line being drawn, or None


class _Out:
    """Stands in for sys.stdout or sys.stderr while a line is drawn."""

    def __init__(self, line, stream):
        self._line, self._stream = line, stream

    def write(self, text):
        with _lock:
            self._line.clear()
            n = self._stream.write(text)
            if text:
                # Part of a line, with no end yet: the spinner waits until it ends
                self._line.open = not text.endswith("\n")
                self._line.last = time.monotonic()
            self._stream.flush()
        return n

    def writelines(self, lines):
        for text in lines:
            self.write(text)

    def __getattr__(self, name):
        return getattr(self._stream, name)


class _Line:
    def __init__(self, text):
        self.text, self.began = text, time.monotonic()
        self.last, self.drawn, self.open, self.frame = self.began, False, False, 0
        self.thread = None

    def start(self):
        self.out, self.err = sys.stdout, sys.stderr
        utf8 = (self.out.encoding or "").lower().replace("-", "") == "utf8"
        self.frames = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏" if utf8 else "|/-\\"
        self.last = time.monotonic()
        self.ended = threading.Event()
        sys.stdout, sys.stderr = _Out(self, self.out), _Out(self, self.err)
        self.thread = threading.Thread(target=self.run, args=(self.ended,), daemon=True)
        self.thread.start()

    def stop(self):
        self.ended.set()
        self.thread.join()
        with _lock:
            self.clear()
            sys.stdout, sys.stderr = self.out, self.err

    def run(self, ended):
        while not ended.wait(EVERY):
            with _lock:
                now = time.monotonic()
                if self.open or now - self.last < QUIET:
                    continue
                s = int(now - self.began)
                took = f"{s // 3600}h{s % 3600 // 60:02d}m" if s >= 3600 else f"{s // 60}m{s % 60:02d}s" if s >= 60 else f"{s}s"
                # Cut to one row: a longer line would wrap and couldn't be cleared
                room = max(shutil.get_terminal_size((80, 24)).columns - len(took) - 7, 8)
                text = "".join(c if c.isprintable() else " " for c in self.text)[:room]
                text = text.encode(self.out.encoding or "ascii", "replace").decode(self.out.encoding or "ascii")
                self.out.write(f"\r\033[K  \033[2m{self.frames[self.frame % len(self.frames)]} {text}, {took}\033[0m")
                self.out.flush()
                self.drawn = True
                self.frame += 1

    def clear(self):
        if self.drawn:
            self.out.write("\r\033[K")
            self.drawn = False


def _terminal():
    try:
        return sys.stdout.isatty() and sys.stderr.isatty() and os.environ.get("TERM", "dumb") != "dumb"
    except (AttributeError, ValueError):
        return False


def active():
    """Whether a line is being drawn, so the regular progress messages can be left out."""
    return _line is not None


@contextlib.contextmanager
def spinner(text):
    """Draws the line until the block ends. Inside another spinner it only names the step."""
    global _line
    if _line is not None:
        was = _line.text
        step(text)
        try:
            yield
        finally:
            step(was)
        return
    if not _terminal():
        yield
        return
    line = _line = _Line(text)
    line.start()
    try:
        yield
    finally:
        _line = None
        line.stop()


@contextlib.contextmanager
def paused():
    """No line, and the real sys.stdout and sys.stderr, until the block ends."""
    global _line
    line = _line
    if line is None:
        yield
        return
    _line = None
    line.stop()
    try:
        yield
    finally:
        line.open = False
        _line = line
        line.start()


def step(text):
    line = _line
    if line is not None:
        line.text = text


def track(items, total, text):
    """The items one by one, with "text: 3 of 80" on the line."""
    step(f"{text}: 0 of {total}")
    for n, item in enumerate(items, 1):
        step(f"{text}: {n} of {total}")
        yield item
