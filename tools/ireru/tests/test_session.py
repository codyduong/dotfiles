"""The progress line of a silent step, on a terminal and off one, with a fake clock. A child's stderr line that arrives
while the line is on screen must come out whole."""

from __future__ import annotations

import itertools
import re
import time

import pytest

from ireru import session


def clock_at(*readings: float) -> session.Progress:
    times = iter(readings)
    return session.Progress("checking 55 host packages (winget)", live=False, clock=lambda: next(times))


def test_off_a_terminal_a_step_is_a_start_line_and_a_done_line(capsys: pytest.CaptureFixture[str]) -> None:
    with clock_at(100.0, 141.6):
        session.echo("mise WARN winget is slow\n")
    assert capsys.readouterr() == (
        "",
        "checking 55 host packages (winget)...\n"
        "mise WARN winget is slow\n"
        "checking 55 host packages (winget)... done in 41s\n",
    )


def test_a_step_that_raises_says_so_and_the_error_still_surfaces(capsys: pytest.CaptureFixture[str]) -> None:
    with pytest.raises(RuntimeError, match="mise exited 1"), clock_at(100.0, 103.0):
        raise RuntimeError("mise exited 1")
    assert capsys.readouterr().err == (
        "checking 55 host packages (winget)...\n"
        "checking 55 host packages (winget)... failed after 3s\n"
    )


def test_on_a_terminal_a_child_line_is_printed_whole_above_the_ticker(capsys: pytest.CaptureFixture[str]) -> None:
    now = [100.0]
    with session.Progress("checking 15 PowerShell modules", live=True, clock=lambda: now[0], every=3600):
        now[0] = 107.2
        session.echo("mise WARN winget is slow\n")
        now[0] = 112.0
    ticker = "checking 15 PowerShell modules... 0s"
    assert capsys.readouterr().err == (
        f"\r{ticker}"
        f"\r{' ' * len(ticker)}\r"  # wiped before the child's line
        "mise WARN winget is slow\n"
        "\rchecking 15 PowerShell modules... 7s"
        "\rchecking 15 PowerShell modules... done in 12s\n"
    )


def test_on_a_terminal_the_seconds_count_up_on_one_line_and_end_with_the_total(capsys: pytest.CaptureFixture[str]) -> None:
    seconds = itertools.count(100)  # every reading is one second later
    with session.Progress("checking 81 mise tools", live=True, clock=lambda: next(seconds), every=0.001):
        time.sleep(0.05)
    err = capsys.readouterr().err
    frames = re.fullmatch(r"((?:\rchecking 81 mise tools\.\.\. \d+s)+)\rchecking 81 mise tools\.\.\. done in (\d+)s\n", err)
    assert frames is not None, err
    counted = [int(n) for n in re.findall(r"(\d+)s", frames[1])]
    assert len(counted) >= 3 and counted == sorted(set(counted)) and int(frames[2]) > counted[-1]
