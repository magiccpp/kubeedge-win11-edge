param([string]$From='19:52:40',[string]$To='20:09:10')
# EdgeCore (klog) errors/warnings in a time window, grouped by message shape
$l = Get-Content C:\var\log\kubeedge\edgecore.log | Where-Object { $_ -match '^[EW]\d{4} (\d\d:\d\d:\d\d)' -and $Matches[1] -ge $From -and $Matches[1] -le $To }
"E/W lines in window ${From}..${To}: $($l.Count)"
$l | ForEach-Object { $s = ($_ -replace '^([EW])\d{4} [\d:.]+\s+\d+ ','$1 ') -replace '[0-9a-f]{12,}','<id>' -replace '\d+\.\d+\.\d+\.\d+:\d+','<addr>' -replace 'pod="[^"]+"','pod=<p>' -replace '-[a-z0-9]{8,10}-[a-z0-9]{5}','-<pod>'; $s.Substring(0,[Math]::Min(170,$s.Length)) } | Group-Object | Sort-Object Count -Descending | Select-Object -First 14 | ForEach-Object { "{0,5}  {1}" -f $_.Count,$_.Name }
"--- memory/OOM/evict mentions in window"
(Get-Content C:\var\log\kubeedge\edgecore.log | Where-Object { $_ -match '^[IEW]\d{4} (\d\d:\d\d:\d\d)' -and $Matches[1] -ge $From -and $Matches[1] -le $To -and $_ -match 'OOM|evict|memory pressure|MemoryPressure|Killing' } | Select-Object -First 6 | ForEach-Object { $_.Substring(0,[Math]::Min(200,$_.Length)) })
