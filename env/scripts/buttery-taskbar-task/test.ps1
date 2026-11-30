# Read-only. Passes when a Scheduled Task named `ButteryTaskbar` exists in the root folder. It does not compare it with the XML.
if (Get-ScheduledTask -TaskName 'ButteryTaskbar' -TaskPath '\' -ErrorAction SilentlyContinue) { exit 0 }
exit 1
