# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""The one entry point on every OS: `uv run --script tools/ireru/run.py <verb>`.

PEP 723 inline metadata tells uv which Python to find (or download) and that nothing needs installing. There is no
project environment to sync, no build backend, no PyPI access at run time. The launchers stage0 writes are one line each:
  unix:     exec uv run --script "$HOME/dotfiles/tools/ireru/run.py" "$@"
  Termux:   UV_PYTHON_PREFERENCE=only-system exec uv run --script "$HOME/dotfiles/tools/ireru/run.py" "$@"
  Windows:  uv run --script "%USERPROFILE%\\dotfiles\\tools\\ireru\\run.py" %*
On Termux, only-system (also set by stage0) keeps uv from fetching an Android CPython: `pkg install python` is the
interpreter. This file cannot set it, because uv has chosen a Python before any line here runs.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "src"))

from ireru.cli import main  # noqa: E402

raise SystemExit(main(sys.argv[1:]))
