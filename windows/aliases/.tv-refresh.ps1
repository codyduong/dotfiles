# Keeps the Samsung TV at its top refresh rate. Runs under Windows PowerShell 5.1 (TvRefresh task),
# which still has the WinRT bridge for toasts that pwsh 7 dropped.
#
# The TV advertises a reduced mode list whenever Input Signal Plus or Game Mode turns itself off,
# and only the TV remote can turn them back on, so that case raises a toast instead of a fix. A switch that doesn't
# hold makes it stop switching (see Invoke-TvCheck), so a mode that crashes the driver can't loop.
#
# Logon, wake, a TV power cycle and a TV mode flip all re-send the TV's EDID, which raises
# DisplaySettingsChanged, so the script sleeps on that event instead of polling. It must run with
# -MTA: on an STA thread SystemEvents puts its window on that thread, which Wait-Event never pumps.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'the functions below read them from script scope')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'runs unattended from a logon task; nobody to confirm')]
param(
  [string]$Manufacturer = 'SAM',
  [int]$ExpectedHz = 144,
  [string]$LogPath = (Join-Path $env:LOCALAPPDATA 'tv-refresh.log'),
  [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'tv-refresh.state.json'),
  [int]$SettleMinutes = 10
)

Add-Type @'
using System;
using System.Runtime.InteropServices;

public static class TvDisplay {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DISPLAY_DEVICE {
    public int cb;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
    public int StateFlags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
  }

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
    public int dmFields;
    public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public short dmLogPixels;
    public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }

  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern bool EnumDisplayDevices(string device, int index, ref DISPLAY_DEVICE info, int flags);

  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE info);

  [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern int ChangeDisplaySettingsEx(string device, ref DEVMODE mode, IntPtr hwnd, int flags, IntPtr param);
}
'@

$ENUM_REGISTRY_SETTINGS = -2
$DISPLAY_DEVICE_ATTACHED_TO_DESKTOP = 0x1
$DM_DISPLAYFREQUENCY = 0x400000
$CDS_UPDATEREGISTRY = 0x1

function Initialize-DevMode {
  $mode = New-Object TvDisplay+DEVMODE
  $mode.dmSize = [Runtime.InteropServices.Marshal]::SizeOf($mode)
  $mode
}

function Find-TvDisplay {
  for ($i = 0; ; $i++) {
    $adapter = New-Object TvDisplay+DISPLAY_DEVICE
    $adapter.cb = [Runtime.InteropServices.Marshal]::SizeOf($adapter)
    # PowerShell passes $null to a string parameter as "", which EnumDisplayDevices rejects.
    if (-not [TvDisplay]::EnumDisplayDevices([NullString]::Value, $i, [ref]$adapter, 0)) { return }
    if (-not ($adapter.StateFlags -band $DISPLAY_DEVICE_ATTACHED_TO_DESKTOP)) { continue }

    $monitor = New-Object TvDisplay+DISPLAY_DEVICE
    $monitor.cb = [Runtime.InteropServices.Marshal]::SizeOf($monitor)
    if ([TvDisplay]::EnumDisplayDevices($adapter.DeviceName, 0, [ref]$monitor, 0) -and $monitor.DeviceID -match "^MONITOR\\($Manufacturer[0-9A-F]{4})\\") {
      return [pscustomobject]@{ Name = $adapter.DeviceName; ProductCode = $Matches[1] }
    }
  }
}

function Get-TvState {
  $tv = Find-TvDisplay
  if (-not $tv) { return [pscustomobject]@{ Kind = 'absent'; Detail = 'no TV attached' } }

  $saved = Initialize-DevMode
  [void][TvDisplay]::EnumDisplaySettings($tv.Name, $ENUM_REGISTRY_SETTINGS, [ref]$saved)

  $maxHz = 0
  for ($i = 0; ; $i++) {
    $mode = Initialize-DevMode
    if (-not [TvDisplay]::EnumDisplaySettings($tv.Name, $i, [ref]$mode)) { break }
    if ($mode.dmPelsWidth -eq $saved.dmPelsWidth -and $mode.dmPelsHeight -eq $saved.dmPelsHeight -and $mode.dmDisplayFrequency -gt $maxHz) {
      $maxHz = $mode.dmDisplayFrequency
    }
  }

  $detail = "$($tv.ProductCode) $($tv.Name) saved $($saved.dmPelsWidth)x$($saved.dmPelsHeight)@$($saved.dmDisplayFrequency) max $maxHz"
  $kind = if ($maxHz -lt $ExpectedHz) { 'degraded' } elseif ($saved.dmDisplayFrequency -lt $maxHz) { 'below-max' } else { 'ok' }
  [pscustomobject]@{ Kind = $kind; Detail = $detail; Tv = $tv; Saved = $saved; MaxHz = $maxHz }
}

function Set-TvRefreshRate($state) {
  $mode = $state.Saved
  $mode.dmFields = $DM_DISPLAYFREQUENCY
  $mode.dmDisplayFrequency = $state.MaxHz
  [TvDisplay]::ChangeDisplaySettingsEx($state.Tv.Name, [ref]$mode, [IntPtr]::Zero, $CDS_UPDATEREGISTRY, [IntPtr]::Zero)
}

function Show-Toast([string]$title, [string]$body) {
  [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
  [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
  $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
  $xml.LoadXml("<toast><visual><binding template='ToastGeneric'><text>$title</text><text>$body</text></binding></visual></toast>")
  $powershellAppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
  [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($powershellAppId).Show((New-Object Windows.UI.Notifications.ToastNotification $xml))
}

function Add-TvLog([string]$line) {
  Add-Content -Path $LogPath -Value "$(Get-Date -Format s) $line"
}

function Get-NowSeconds { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }

# lastSwitch: when the watchdog last switched (Unix seconds). hold: a switch didn't hold, so it stopped switching. On
# disk, because a driver crash can end in a logoff or reboot, and a fresh process must not start the loop again.
# No file is a first run. A file that doesn't read as both fields reads as a hold: a crash is what would damage it.
function Get-TvMemory {
  if (-not (Test-Path -LiteralPath $StatePath)) { return [pscustomobject]@{ lastSwitch = 0; hold = $false } }
  try { $saved = Get-Content -LiteralPath $StatePath -Raw | ConvertFrom-Json } catch { $saved = $null }
  if ($saved -and $saved.hold -is [bool] -and $null -ne ($saved.lastSwitch -as [long])) {
    return [pscustomobject]@{ lastSwitch = [long]$saved.lastSwitch; hold = $saved.hold }
  }
  Add-TvLog "unreadable $StatePath; holding"
  [pscustomobject]@{ lastSwitch = 0; hold = $true }
}

# Written beside the file, then moved over it, so a crash mid-write leaves the previous file whole.
function Set-TvMemory($memory) {
  $memory | ConvertTo-Json -Compress | Set-Content -LiteralPath "$StatePath.tmp"
  Move-Item -LiteralPath "$StatePath.tmp" -Destination $StatePath -Force
}

# A drop below the top rate within SettleMinutes of a switch means the switch didn't hold, from a driver recovering
# or you lowering the rate; the two look the same. Then the watchdog holds: it stops switching and says so once,
# because switching again could loop on a mode that crashes the driver. The hold ends at the first display change
# after the TV has run at the top rate for SettleMinutes, which proves that rate safe (you set it yourself, or the TV
# got there on its own); so a rate that crashes only later costs one switch per SettleMinutes, not a tight loop. It is
# time based on purpose: the TV's model code (SAM78BB, SAM7916 with Game Mode off) and brief absences during a driver
# reset don't mark connections reliably. A clock stepping back can only keep a hold longer.
$script:lastKind = $null
$script:okSince = $null
function Invoke-TvCheck {
  $state = Get-TvState
  if ($state.Kind -eq $script:lastKind) { return }
  $script:lastKind = $state.Kind
  Add-TvLog "$($state.Kind): $($state.Detail)"
  $now = Get-NowSeconds
  $settle = $SettleMinutes * 60
  $memory = Get-TvMemory
  # this check ends the stretch at the top rate that began when the TV last reached it
  if ($memory.hold -and $null -ne $script:okSince -and $now - $script:okSince -ge $settle) {
    $memory.hold = $false
    Add-TvLog "ran $SettleMinutes min at the top rate; switching again when needed"
  }
  $script:okSince = if ($state.Kind -eq 'ok') { $now } else { $null }
  if ($state.Kind -eq 'degraded') {
    Show-Toast 'Samsung TV dropped to a lower refresh rate' "It now offers $($state.MaxHz) Hz. Re-enable Input Signal Plus and Game Mode for this HDMI port."
  }
  if ($state.Kind -eq 'below-max') {
    if ($memory.hold) {
      Add-TvLog "holding; not switching"
    } elseif ($now - $memory.lastSwitch -lt $settle) {
      $memory.hold = $true
      Add-TvLog "fell back within $SettleMinutes min of the switch; holding"
      Show-Toast 'Samsung TV refresh rate fell back' "It dropped to $($state.Saved.dmDisplayFrequency) Hz within $SettleMinutes minutes of switching to $($state.MaxHz) Hz, so the watchdog stopped switching. Set $($state.MaxHz) Hz yourself once it's safe; after $SettleMinutes minutes there, it switches again when needed."
    } else {
      $memory.lastSwitch = $now
      # saved before switching: if the switch crashes the driver into a logoff or reboot, the next process sees it
      Set-TvMemory $memory
      Add-TvLog "set $($state.MaxHz) Hz -> ChangeDisplaySettingsEx $(Set-TvRefreshRate $state)"
    }
  }
  Set-TvMemory $memory
}

Add-TvLog "start pid $PID"
Register-ObjectEvent -InputObject ([Microsoft.Win32.SystemEvents]) -EventName DisplaySettingsChanged -SourceIdentifier DisplayChanged | Out-Null
Invoke-TvCheck
while ($true) {
  Wait-Event -SourceIdentifier DisplayChanged | Remove-Event
  # A TV reconnect raises a burst of changes; check once it settles.
  Start-Sleep -Seconds 3
  Remove-Event -SourceIdentifier DisplayChanged -ErrorAction SilentlyContinue
  Invoke-TvCheck
}
