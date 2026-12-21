# Clean restart of EdgeCore with timing: stop, wait until the process is gone, pause, start.
param([int]$Pause = 3)
$p = Get-Process edgecore -ErrorAction SilentlyContinue | Select-Object -First 1
"$(Get-Date -Format T) stopping pid $($p.Id)"
$t0 = Get-Date
Stop-Service edgecore -Force -ErrorAction SilentlyContinue
for ($i = 0; $i -lt 60 -and (Get-Process edgecore -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
"$(Get-Date -Format T) process gone after $([int]((Get-Date) - $t0).TotalMilliseconds) ms; service $((Get-Service edgecore).Status)"
Start-Sleep $Pause
Start-Service edgecore -ErrorAction SilentlyContinue
$q = Get-Process edgecore -ErrorAction SilentlyContinue | Select-Object -First 1
"$(Get-Date -Format T) started pid $($q.Id)"
Start-Sleep 12
$r = Get-Process edgecore -ErrorAction SilentlyContinue | Select-Object -First 1
"$(Get-Date -Format T) after 12 s: pid $($r.Id) ($(if ($r.Id -eq $q.Id) { 'same process, start was clean' } else { 'different process: first start died' })); service $((Get-Service edgecore).Status)"
