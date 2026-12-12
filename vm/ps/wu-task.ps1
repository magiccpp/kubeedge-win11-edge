# Registers and starts a SYSTEM scheduled task that installs the latest cumulative
# update through the Windows Update API (the API refuses to work in an SSH session).
# No automatic reboot. Progress: C:\ke\wu.log
$worker = @'
$log = 'C:\ke\wu.log'
function L($m) { "$(Get-Date -Format s) $m" | Add-Content $log }
try {
  L 'search'
  $s = New-Object -ComObject Microsoft.Update.Session
  $r = $s.CreateUpdateSearcher().Search("IsInstalled=0 and Type='Software' and IsHidden=0")
  $c = New-Object -ComObject Microsoft.Update.UpdateColl
  foreach ($u in $r.Updates) { L "found: $($u.Title) [$([int]($u.MaxDownloadSize/1MB)) MB]"; if ($u.Title -match 'Cumulative Update|Security Update \(KB\d+\) \(26100') { if (-not $u.EulaAccepted) { $u.AcceptEula() }; [void]$c.Add($u) } }
  if ($c.Count -eq 0) { L 'nothing to install'; L 'DONE'; return }
  L "download $($c.Count)"
  $d = $s.CreateUpdateDownloader(); $d.Updates = $c; $dr = $d.Download(); L "download result $($dr.ResultCode)"
  L 'install'
  $i = $s.CreateUpdateInstaller(); $i.Updates = $c; $ir = $i.Install()
  L "install result $($ir.ResultCode) rebootRequired=$($ir.RebootRequired)"
} catch { L "ERROR $($_.Exception.Message)" }
L 'DONE'
'@
[IO.File]::WriteAllText('C:\ke\wu-worker.ps1', $worker)
Remove-Item C:\ke\wu.log -ErrorAction SilentlyContinue
$a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\ke\wu-worker.ps1'
Register-ScheduledTask -TaskName 'lab-wu' -Action $a -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName 'lab-wu'
'windows update task started'
