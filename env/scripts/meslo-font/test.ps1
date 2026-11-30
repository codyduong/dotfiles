# Read-only. Passes when a Meslo Nerd Font is registered system-wide.
$fonts = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts'
if ($fonts.PSObject.Properties.Name | Where-Object { $_ -like 'MesloLGS Nerd Font*' }) { exit 0 }
exit 1