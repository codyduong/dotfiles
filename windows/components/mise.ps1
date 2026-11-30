# Shims, not the per-prompt PATH rewrite: one entry per tool (80+) pushes PATH past the 8191 characters cmd.exe accepts.
(&mise activate pwsh --shims) | Out-String | Invoke-Expression
