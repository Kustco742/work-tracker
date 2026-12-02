# Opens the Work Tracker window: the page in its own Edge/Chrome app window (no tabs, no address bar).
$ErrorActionPreference = 'SilentlyContinue'
$dir = Join-Path $env:USERPROFILE '.worktracker'
$portFile = Join-Path $dir 'port'

function Get-Port {
    if (Test-Path $portFile) {
        $p = (Get-Content $portFile -Raw).Trim()
        try {
            $c = New-Object System.Net.Sockets.TcpClient
            $c.Connect('127.0.0.1', [int]$p)
            $c.Close()
            return [int]$p
        } catch { }
    }
    return 0
}

$port = Get-Port
if ($port -eq 0) {
    # the agent is not running: start it and wait for it
    Start-Process -FilePath (Join-Path $env:WINDIR 'System32\wscript.exe') -ArgumentList ('"' + (Join-Path $dir 'launch.vbs') + '" agent') -WindowStyle Hidden
    for ($i = 0; $i -lt 40 -and $port -eq 0; $i++) { Start-Sleep -Milliseconds 500; $port = Get-Port }
}
if ($port -eq 0) {
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show('Work Tracker agent did not start. See ' + (Join-Path $dir 'agent-error.log'), 'Work Tracker') | Out-Null
    exit 1
}

$url = "http://127.0.0.1:$port/"
$pf86 = ${env:ProgramFiles(x86)}
$browsers = @(
    (Join-Path $pf86 'Microsoft\Edge\Application\msedge.exe'),
    (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
    (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
    (Join-Path $pf86 'Google\Chrome\Application\chrome.exe'),
    (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe')
)
$exe = $browsers | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if ($exe) {
    Start-Process -FilePath $exe -ArgumentList @("--app=$url", '--window-size=480,820')
} else {
    Start-Process $url   # no Edge/Chrome: default browser, in a normal tab
}
