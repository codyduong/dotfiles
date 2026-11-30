# Read-only. Passes when a Scheduled Task named `Komorebi` exists in the root folder. It does not compare it with the XML.
if (Get-ScheduledTask -TaskName 'Komorebi' -TaskPath '\' -ErrorAction SilentlyContinue) { exit 0 }
exit 1
