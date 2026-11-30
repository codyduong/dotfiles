# exit 0 = already satisfied. Side-effect free.
if (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\Windows\Fonts" -Filter 'MesloLGS*' -ErrorAction SilentlyContinue) { exit 0 } else { exit 1 }
