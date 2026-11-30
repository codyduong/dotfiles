# Appends mise's shims directory to the User PATH. The value is read and written raw as REG_EXPAND_SZ, because
# [Environment]::SetEnvironmentVariable would store the expanded text as REG_SZ and freeze every %VAR% entry.
# Writing the value raw skips the broadcast SetEnvironmentVariable would send, so this sends WM_SETTINGCHANGE
# ("Environment") itself; Explorer then rebuilds its environment and programs it starts see the new PATH.
$ErrorActionPreference = 'Stop'
$shims = Join-Path $env:LOCALAPPDATA 'mise\shims'
$key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
try {
    $raw = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $segments = @($raw.Split(';') | Where-Object { $_ })
    if (@($segments | Where-Object { [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') -ieq $shims }).Count) { exit 0 }
    $key.SetValue('Path', (@($segments) + $shims) -join ';', [Microsoft.Win32.RegistryValueKind]::ExpandString)
}
finally { $key.Dispose() }

Add-Type -Namespace Winstate -Name User32 -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@
$HWND_BROADCAST = [IntPtr]0xffff
$WM_SETTINGCHANGE = 0x1A
$SMTO_ABORTIFHUNG = 0x2
$result = [UIntPtr]::Zero
[void][Winstate.User32]::SendMessageTimeout($HWND_BROADCAST, $WM_SETTINGCHANGE, [UIntPtr]::Zero, 'Environment', $SMTO_ABORTIFHUNG, 5000, [ref]$result)
Write-Output "added $shims to the User PATH and broadcast the change; programs started from Explorer from now on see it"
