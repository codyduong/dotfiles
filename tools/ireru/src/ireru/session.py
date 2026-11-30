"""This process's surroundings, where Windows differs: whether a person is at the console, and PATH as the registry
has it now. Callers reach these as `session.interactive()` and `session.refresh_env()`, so a test replaces each once."""

from __future__ import annotations

import os
import sys


def interactive() -> bool:
    """Prompts only on a terminal. Anywhere else a verb takes its default and says so. Windows calls the NUL device
    a tty too, so there the console itself must answer."""
    if not sys.stdin.isatty():
        return False
    if sys.platform != "win32":
        return True
    import ctypes
    import msvcrt

    handle = msvcrt.get_osfhandle(sys.stdin.fileno())
    return bool(ctypes.windll.kernel32.GetConsoleMode(handle, ctypes.byref(ctypes.c_ulong())))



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

