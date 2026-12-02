' Starts Work Tracker without a console window.
'   launch.vbs agent   keeps the background agent alive (restarts it if it ever dies)
'   launch.vbs app     opens the window
Set sh = CreateObject("WScript.Shell")
dir = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.worktracker"
base = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """
If WScript.Arguments.Count > 0 Then
  mode = WScript.Arguments(0)
Else
  mode = "app"
End If
If mode = "agent" Then
  Do
    sh.Run base & dir & "\agent.ps1""", 0, True
    WScript.Sleep 10000
  Loop
Else
  sh.Run base & dir & "\open.ps1""", 0, False
End If
