# Who can be holding the USB camera? Lists every process on the host that has winusb.dll loaded
# (containers included), the container it belongs to, and whether containerd / HCS still know that
# container. An "ORPHAN" keeps the camera although Kubernetes believes the container is gone.
# usage: cam-holders.ps1 [-Kill]     -Kill ends orphans only
param([switch]$Kill)
$env:CONTAINERD_NAMESPACE = 'k8s.io'
$cd = 'C:\Program Files\containerd'
# pid -> container id, from containerd's own task list
$tasks = @{}
& "$cd\ctr.exe" tasks ls 2>$null | Select-Object -Skip 1 | ForEach-Object {
    $f = $_ -split '\s+'; if ($f.Count -ge 3) { $tasks[$f[0]] = $f[2] } }
$running = @(& "$cd\crictl.exe" ps -q 2>$null)
$hcs = @(Get-ComputeProcess -ErrorAction SilentlyContinue)
$n = 0
foreach ($p in Get-Process | Where-Object { $_.SessionId -ge 1 -and $_.ProcessName -notmatch '^(csrss|wininit|services|lsass|svchost|smss|CExecSvc|fontdrvhost)$' }) {
    if (-not ($p.Modules.ModuleName -contains 'winusb.dll')) { continue }
    $n++
    # all processes of a container share its session; the shim's main process gives the id
    $mate = Get-Process | Where-Object { $_.SessionId -eq $p.SessionId } | ForEach-Object Id
    $cid = $tasks.Keys | ForEach-Object { $k = $_; $k } | Where-Object {
        $pids = & "$cd\ctr.exe" tasks ps $_ 2>$null | Select-Object -Skip 1 | ForEach-Object { ($_ -split '\s+')[0] }
        $pids -contains "$($p.Id)" } | Select-Object -First 1
    $st = if (-not $cid) { 'ORPHAN: no containerd task has this process' }
          elseif ($running -contains $cid) { 'ok, running in Kubernetes' }
          else { "containerd task $($tasks[$cid]), not a running Kubernetes container" }
    '{0} pid {1} session {2} started {3:MM-dd HH:mm:ss} container {4} -> {5}' -f $p.ProcessName, $p.Id, $p.SessionId, $p.StartTime, $(if ($cid) { $cid.Substring(0, [math]::Min(12, $cid.Length)) } else { '-' }), $st
    if ($Kill -and -not $cid) { Stop-Process -Id $p.Id -Force; "  killed pid $($p.Id)" }
}
if (-not $n) { 'no process has winusb.dll loaded' }
"HCS containers: $($hcs.Count), containerd tasks: $($tasks.Count), running in CRI: $($running.Count), shims: $(@(Get-Process containerd-shim-runhcs-v1 -ErrorAction SilentlyContinue).Count)"
