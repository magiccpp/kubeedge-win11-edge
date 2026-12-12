param([string]$From='05:22:20',[string]$To='05:36:00')
$env:CONTAINERD_NAMESPACE='k8s.io'
"now $(Get-Date -Format T)"; crictl pods 2>&1 | Out-String -Width 200; crictl ps -a 2>&1 | Out-String -Width 200
$all = Get-Content C:\var\log\kubeedge\edgecore.log | Where-Object { $_ -match '^[IEW]1213 (\d\d:\d\d:\d\d)' -and $Matches[1] -ge $From -and $Matches[1] -le $To }
"lines in window: $($all.Count)"
$l = $all | Where-Object { $_ -match '^[EW]' -and $_ -notmatch 'edgestream|websocket|ws.go|edgehub|common.go:101|healthz/syncloop' }
$l | ForEach-Object { $s = ($_ -replace '^([EW])\d{4} [\d:.]+\s+\d+ ','$1 ') -replace '[0-9a-f]{12,}','<id>' -replace 'pod="[^"]+"','pod=<p>' -replace 'podUID="[^"]+"','' -replace '-[a-z0-9]{8,10}-[a-z0-9]{5}','-<pod>'; $s.Substring(0,[Math]::Min(420,$s.Length)) } | Group-Object | Sort-Object Count -Descending | Select-Object -First 12 | ForEach-Object { "{0,5}  {1}" -f $_.Count,$_.Name; '' }
"--- info lines about pods/sandboxes (first 25)"
$all | Where-Object { $_ -match '^I' -and $_ -match 'SyncLoop (ADD|UPDATE|REMOVE|DELETE|PLEG|RECONCILE)|RunPodSandbox|No sandbox|Creating|StartContainer|pod_workers|Killing|admit|NodeNotReady|node not|Skipping pod|network is not ready|NetworkReady|Starting to sync|syncLoop' } | Select-Object -First 25 | ForEach-Object { $_.Substring(0,[Math]::Min(300,$_.Length)) }
