# Replaces the device plugin binary with C:\ke\win-accel-device-plugin.exe and restarts its task.
# -PluginArgs "<flags>" also rewrites the task's command line (use -PluginArgs " " for no flags).
param([string]$PluginArgs)
Stop-ScheduledTask win-accel-device-plugin -ErrorAction SilentlyContinue
Get-Process win-accel-device-plugin -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 2
$a = (Get-ScheduledTask win-accel-device-plugin).Actions[0]; "task: $($a.Execute) $($a.Arguments)"
$dst = (Get-ChildItem 'C:\Program Files\containerd','C:\usr\local\bin','C:\ke' -Recurse -Filter win-accel-device-plugin.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
"found: $($dst -join '; ')"
foreach ($d in $dst) { if ($d -ne 'C:\ke\win-accel-device-plugin.exe') { Copy-Item C:\ke\win-accel-device-plugin.exe $d -Force } }
if ($PSBoundParameters.ContainsKey('PluginArgs')) {
  $exe = 'C:\Program Files\containerd\win-accel-device-plugin.exe'
  $act = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"`"$exe`" $($PluginArgs.Trim()) >> C:\var\log\kubeedge\device-plugin.log 2>&1`""
  Set-ScheduledTask -TaskName win-accel-device-plugin -Action $act | Out-Null
  "new task arguments: $($act.Arguments)"
}
Start-ScheduledTask win-accel-device-plugin; Start-Sleep 12
Get-Content C:\var\log\kubeedge\device-plugin.log -Tail 8
