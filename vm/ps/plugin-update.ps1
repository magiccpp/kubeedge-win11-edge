Stop-ScheduledTask win-accel-device-plugin -ErrorAction SilentlyContinue
Get-Process win-accel-device-plugin -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 2
$a = (Get-ScheduledTask win-accel-device-plugin).Actions[0]; "task: $($a.Execute) $($a.Arguments)"
$dst = (Get-ChildItem 'C:\Program Files\containerd','C:\usr\local\bin','C:\ke' -Recurse -Filter win-accel-device-plugin.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
"found: $($dst -join '; ')"
foreach ($d in $dst) { if ($d -ne 'C:\ke\run\win-accel-device-plugin.exe') { Copy-Item C:\ke\run\win-accel-device-plugin.exe $d -Force } }
Start-ScheduledTask win-accel-device-plugin; Start-Sleep 6
Get-Content C:\var\log\kubeedge\device-plugin.log -Tail 8
