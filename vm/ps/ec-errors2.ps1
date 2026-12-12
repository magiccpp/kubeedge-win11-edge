param([string]$From='04:59:30',[string]$To='05:13:30')
$all = Get-Content C:\var\log\kubeedge\edgecore.log | Where-Object { $_ -match '^[IEW]1213 (\d\d:\d\d:\d\d)' -and $Matches[1] -ge $From -and $Matches[1] -le $To }
"lines in window: $($all.Count)"
$l = $all | Where-Object { $_ -match '^[EW]' -and $_ -notmatch 'edgestream|websocket|ws.go|edgehub|common.go:101' }
$l | ForEach-Object { $s = ($_ -replace '^([EW])\d{4} [\d:.]+\s+\d+ ','$1 ') -replace '[0-9a-f]{12,}','<id>' -replace 'pod="[^"]+"','pod=<p>' -replace 'podUID="[^"]+"','' -replace '-[a-z0-9]{8,10}-[a-z0-9]{5}','-<pod>'; $s.Substring(0,[Math]::Min(330,$s.Length)) } | Group-Object | Sort-Object Count -Descending | Select-Object -First 16 | ForEach-Object { "{0,5}  {1}" -f $_.Count,$_.Name; '' }
"--- first lines mentioning pods after boot"
$all | Where-Object { $_ -match 'SyncLoop|token|serviceaccount|MountVolume|sandbox|Starting kubelet|node .* (registered|ready)|metamanager' } | Select-Object -First 14 | ForEach-Object { $_.Substring(0,[Math]::Min(260,$_.Length)) }
