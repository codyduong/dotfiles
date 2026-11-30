# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""The one entry point on every OS: `uv run --script tools/tool/run.py <verb>`.

PEP 723 inline metadata tells uv which Python to find (or download) and that nothing needs installing. There is no
project environment to sync, no build backend, no PyPI access at run time. The launchers stage0 writes are one line each:
  unix:     exec uv run --script "$TOOL_HOME/tools/tool/run.py" "$@"
  Windows:  uv run --script "%USERPROFILE%\\dotfiles\\tools\\tool\\run.py" %*
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "src"))

from tool.cli import main  # noqa: E402

raise SystemExit(main(sys.argv[1:]))
