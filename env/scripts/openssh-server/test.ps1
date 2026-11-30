# Read-only. Passes when sshd runs at boot with the tracked config, the allow-from-anywhere rule is gone, the only sshd
# rule admits exactly run.ps1's addresses, and the default shell is pwsh. It does not read the keys file (admin-only).
$in = [pscustomobject]@{
    remote = @('192.168.1.0/24')
    shell  = "$env:ProgramFiles\PowerShell\7\pwsh.exe"
}
$svc = Get-Service sshd -ErrorAction SilentlyContinue
if (-not $svc -or $svc.StartType -ne 'Automatic' -or $svc.Status -ne 'Running') { exit 1 }
if (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue) { exit 1 }
$rule = Get-NetFirewallRule -Name 'OpenSSH-Server-LAN' -ErrorAction SilentlyContinue
if (-not $rule -or $rule.Enabled -ne 'True') { exit 1 }
$remote = @(($rule | Get-NetFirewallAddressFilter).RemoteAddress)
if (Compare-Object $remote $in.remote) { exit 1 }
$src = Join-Path $PSScriptRoot '../../../windows/.files/%ProgramData%/ssh/sshd_config'
$want = (Get-Content -LiteralPath $src -Raw) -replace '__USER__', $env:USERNAME.ToLower()
$have = Get-Content -LiteralPath "$env:ProgramData\ssh\sshd_config" -Raw -ErrorAction SilentlyContinue
if ($have -ne $want) { exit 1 }
if ((Get-ItemProperty 'HKLM:\SOFTWARE\OpenSSH' -ErrorAction SilentlyContinue).DefaultShell -ne $in.shell) { exit 1 }
exit 0
