# Registers the scheduled task lab-pin-pcores (SYSTEM, at startup): keeps container processes on the P-cores.
# pin-pcores.ps1 must already be in C:\ke. -Remove deletes the task and unpins.
param([switch]$Remove)
Stop-ScheduledTask lab-pin-pcores -ErrorAction SilentlyContinue
if ($Remove) { Unregister-ScheduledTask lab-pin-pcores -Confirm:$false -ErrorAction SilentlyContinue; & C:\ke\pin-pcores.ps1 -Unpin; exit 0 }
$a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\ke\pin-pcores.ps1 -Loop 5'
$t = New-ScheduledTaskTrigger -AtStartup
$s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName lab-pin-pcores -Action $a -Trigger $t -Settings $s -User SYSTEM -RunLevel Highest -Force | Out-Null
Start-ScheduledTask lab-pin-pcores; Start-Sleep 8
"task state: " + (Get-ScheduledTask lab-pin-pcores).State
