# Installs Work Tracker for Windows (per user, no admin rights needed).
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path    # ...\windows
$repo = Split-Path -Parent $root
$dir = Join-Path $env:USERPROFILE '.worktracker'
$wscript = Join-Path $env:WINDIR 'System32\wscript.exe'

Write-Host '-> Installing Work Tracker'

# stop an older copy
Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match '\.worktracker\\(agent\.ps1|launch\.vbs)' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 500

New-Item -ItemType Directory -Force -Path $dir, (Join-Path $dir 'log'), (Join-Path $dir 'cache'), (Join-Path $dir 'icons') | Out-Null
Copy-Item (Join-Path $root 'src\*') $dir -Force
Copy-Item (Join-Path $repo 'src\index.html') $dir -Force
Copy-Item (Join-Path $repo 'assets\icon.png') (Join-Path $dir 'icon.png') -Force
Get-ChildItem $dir -File | Unblock-File -ErrorAction SilentlyContinue

$conf = Join-Path $dir 'apps.conf'
if (-not (Test-Path $conf)) {
    [System.IO.File]::WriteAllText($conf, "Premiere|Premiere~Adobe Premiere Pro|p0`nAfter Effects|After Effects~AfterFX|p1`n")
}
Get-ChildItem (Join-Path $dir 'cache') -Filter *.tsv | Remove-Item -Force -ErrorAction SilentlyContinue

# icon for the shortcuts: a PNG wrapped in an .ico
Add-Type -AssemblyName System.Drawing
$ico = Join-Path $dir 'app.ico'
$src = [System.Drawing.Image]::FromFile((Join-Path $dir 'icon.png'))
$bmp = New-Object System.Drawing.Bitmap 256, 256
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$g.DrawImage($src, 0, 0, 256, 256)
$g.Dispose(); $src.Dispose()
$ms = New-Object System.IO.MemoryStream
$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
$png = $ms.ToArray()
$fs = [System.IO.File]::Create($ico)
$bw = New-Object System.IO.BinaryWriter($fs)
$bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]1)           # ICONDIR: 1 image
$bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([byte]0)  # 256x256, no palette
$bw.Write([UInt16]1); $bw.Write([UInt16]32)                                  # planes, bits per pixel
$bw.Write([UInt32]$png.Length); $bw.Write([UInt32]22)                        # size, offset
$bw.Write($png)
$bw.Close(); $fs.Close()

# shortcuts: autostart for the agent, Start menu entry for the window
$shell = New-Object -ComObject WScript.Shell
$vbs = Join-Path $dir 'launch.vbs'
$startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Work Tracker Agent.lnk'
$lnk = $shell.CreateShortcut($startup)
$lnk.TargetPath = $wscript
$lnk.Arguments = '"' + $vbs + '" agent'
$lnk.WindowStyle = 7
$lnk.IconLocation = $ico
$lnk.Save()
$menu = Join-Path ([Environment]::GetFolderPath('Programs')) 'Work Tracker.lnk'
$lnk = $shell.CreateShortcut($menu)
$lnk.TargetPath = $wscript
$lnk.Arguments = '"' + $vbs + '" app'
$lnk.IconLocation = $ico
$lnk.Save()

# start the agent now and open the window
Start-Process -FilePath $wscript -ArgumentList ('"' + $vbs + '" agent') -WindowStyle Hidden
Start-Sleep -Seconds 4
Start-Process -FilePath $wscript -ArgumentList ('"' + $vbs + '" app') -WindowStyle Hidden

Write-Host ''
Write-Host 'Done. Work Tracker now starts by itself at every login.'
Write-Host 'Open it any time from the Start menu: "Work Tracker" (pin it to the taskbar if you like).'
Write-Host 'If something looks wrong, check: ' (Join-Path $dir 'agent-error.log')
