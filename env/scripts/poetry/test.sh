# Read-only. Passes when uv lists the requested poetry among its installed tools.
poetry=2.5.2
mise exec -- uv tool list 2>/dev/null | grep -qx "poetry v$poetry"
