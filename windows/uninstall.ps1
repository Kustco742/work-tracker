# Removes Work Tracker (your data stays in %USERPROFILE%\.worktracker).
$ErrorActionPreference = 'SilentlyContinue'
Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match '\.worktracker\\(agent\.ps1|launch\.vbs)' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Remove-Item (Join-Path ([Environment]::GetFolderPath('Startup')) 'Work Tracker Agent.lnk') -Force
Remove-Item (Join-Path ([Environment]::GetFolderPath('Programs')) 'Work Tracker.lnk') -Force
Write-Host 'Work Tracker removed. Your data is still in' (Join-Path $env:USERPROFILE '.worktracker')
