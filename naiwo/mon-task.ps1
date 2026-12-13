# mon-worker.ps1 must already be in C:\ke (scp). Registers and starts the monitor task.
Stop-ScheduledTask lab-mon -ErrorAction SilentlyContinue
$a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\ke\mon-worker.ps1'
$t = New-ScheduledTaskTrigger -AtStartup
$s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName lab-mon -Action $a -Trigger $t -Settings $s -User SYSTEM -RunLevel Highest -Force | Out-Null
Remove-Item C:\ke\mon.csv -ErrorAction SilentlyContinue
Start-ScheduledTask lab-mon; Start-Sleep 70
(Get-ScheduledTask lab-mon).State; Get-Content C:\ke\mon.csv -Tail 22
