# Work Tracker background agent (Windows). Started at every login by launch.vbs, runs hidden.
# Logs the foreground app every 5 seconds, builds data.js and serves the page on 127.0.0.1.
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:USERPROFILE '.worktracker'

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\WorkTrackerAgent', [ref]$created)
if (-not $created) { exit 0 }   # already running

try {
    if (-not ('WorkTracker.Agent' -as [type])) {
        Add-Type -Path (Join-Path $dir 'core.cs'), (Join-Path $dir 'shell.cs') `
            -ReferencedAssemblies System.Drawing, System.Windows.Forms, UIAutomationClient, UIAutomationTypes
    }
    $agent = New-Object WorkTracker.Agent
    $agent.Dir = $dir
    $agent.Shell = New-Object WorkTracker.WinShell
    $agent.Start()
    while ($true) { Start-Sleep -Seconds 3600 }
} catch {
    $msg = (Get-Date -Format s) + ' ' + $_.Exception.ToString()
    Add-Content -Path (Join-Path $dir 'agent-error.log') -Value $msg
    exit 1   # launch.vbs starts us again
}
