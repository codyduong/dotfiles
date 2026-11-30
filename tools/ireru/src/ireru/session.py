"""This process's surroundings, where Windows differs: whether a person is at the console, what a silent step is doing,
and PATH as the registry has it now. Callers reach these as `session.interactive()`, `session.progress()` and
`session.refresh_env()`, so a test replaces each once."""

from __future__ import annotations

import os
import sys
import threading
import time
from collections.abc import Callable
from types import TracebackType
from typing import TextIO


def _console(stream: TextIO) -> bool:
    """Windows calls the NUL device a tty too, so there the console itself must answer."""
    if not stream.isatty():
        return False
    if sys.platform != "win32":
        return True
    import ctypes
    import msvcrt

    handle = msvcrt.get_osfhandle(stream.fileno())
    return bool(ctypes.windll.kernel32.GetConsoleMode(handle, ctypes.byref(ctypes.c_ulong())))


def interactive() -> bool:
    """Prompts only on a terminal. Anywhere else a verb takes its default and says so."""
    return _console(sys.stdin)


_screen = threading.Lock()  # the ticker thread and the thread echoing a child's stderr write one line
_ticking: Progress | None = None


class Progress:
    """A step that shows nothing while it runs (a piped mise prints nothing), named with its real count: `checking
    55 host packages (winget)`. On a console the line counts the seconds in place and ends with the total; elsewhere
    it is a start line and a done line. Always on stderr, which no caller parses."""

    def __init__(self, what: str, *, live: bool, clock: Callable[[], float] = time.monotonic, every: float = 1.0) -> None:
        self.what, self.live, self.clock, self.every = what, live, clock, every
        self._start = 0.0
        self._shown = ""  # the ticker text on screen now
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._tick, daemon=True)

    def __enter__(self) -> Progress:
        global _ticking
        sys.stdout.flush()  # our own lines first: they share the terminal
        self._start = self.clock()
        if not self.live:
            _write(f"{self.what}...\n")
            return self
        with _screen:
            _ticking = self
            self._draw()
        self._thread.start()
        return self

    def __exit__(self, kind: type[BaseException] | None, value: BaseException | None, tb: TracebackType | None) -> None:
        global _ticking
        self._stop.set()
        if self.live:
            self._thread.join()
        verdict = "done in" if kind is None else "failed after"
        with _screen:
            _ticking = None
            _write(("\r" if self.live else "") + f"{self.what}... {verdict} {self._seconds()}s\n")

    def _seconds(self) -> int:
        return int(self.clock() - self._start)

    def _tick(self) -> None:
        while not self._stop.wait(self.every):
            with _screen:
                self._draw()

    def _draw(self) -> None:
        self._shown = f"{self.what}... {self._seconds()}s"
        _write(f"\r{self._shown}")

    def _clear(self) -> None:
        _write(f"\r{' ' * len(self._shown)}\r")


def _write(text: str) -> None:
    sys.stderr.write(text)
    sys.stderr.flush()


def progress(what: str) -> Progress:
    return Progress(what, live=_console(sys.stderr))


def echo(line: str) -> None:
    """A line a child wrote to stderr. A ticker on screen is wiped first and drawn again under the line, so neither
    corrupts the other."""
    with _screen:
        if _ticking is None:
            _write(line)
            return
        _ticking._clear()
        _write(line if line.endswith("\n") else line + "\n")
        _ticking._draw()


def ask(prompt: str) -> str:
    """One line from the person. End of input (Ctrl-D, Ctrl-Z) is an empty answer: each prompt's empty answer is its
    no, or its default."""
    try:
        return input(prompt)
    except EOFError:
        print()
        return ""


def refresh_env() -> None:
    """Windows only: rebuild this process's PATH from the registry (Machine, then User), so a program an installer
    just put on PATH is found by the next phase without a second run."""
    if sys.platform == "win32":
        import winreg

        parts: list[str] = []
        for root, sub in (
            (winreg.HKEY_LOCAL_MACHINE, r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"),
            (winreg.HKEY_CURRENT_USER, "Environment"),
        ):
            try:
                with winreg.OpenKey(root, sub) as key:
                    value, _ = winreg.QueryValueEx(key, "Path")
            except FileNotFoundError:  # no User Path yet
                continue
            parts.append(winreg.ExpandEnvironmentStrings(str(value)))
        os.environ["PATH"] = ";".join(p for p in parts if p)

