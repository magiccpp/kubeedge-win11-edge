param([string]$From = '')
# naiwo-edge variant: also summarises the gpu rows (cpu columns = engine utilisation %, mem = ovms GPU memory MB).
$env:CONTAINERD_NAMESPACE='k8s.io'
$m = Import-Csv C:\ke\mon.csv | Where-Object { $_.time -ge $From -and -not ($_.scope -eq 'container' -and [double]$_.mem_mb -eq 0) }   # skip exited containers
"window: $($m[0].time) .. $($m[-1].time)  rows=$($m.Count)  monitor errors=$(($m | Where-Object scope -eq 'error').Count)"
"{0,-10} {1,-24} {2,4} {3,8} {4,8} {5,8} {6,8} {7,8} {8,10} {9,10}" -f 'scope','name','n','cpu_avg','cpu_max','mem_min','mem_avg','mem_max','first10avg','last10avg'
$m | Where-Object { $_.scope -in 'host','container','hostproc','gpu' } | Group-Object scope,name | ForEach-Object {
  $g = $_.Group; $cpu = $g | ForEach-Object { [double]$_.cpu_pct }; $mem = $g | ForEach-Object { [double]$_.mem_mb }
  $k = [Math]::Min(20, [int]($g.Count/3)); if ($k -lt 1) { $k = 1 }
  "{0,-10} {1,-24} {2,4} {3,8:f1} {4,8:f1} {5,8:f0} {6,8:f0} {7,8:f0} {8,10:f0} {9,10:f0}" -f $g[0].scope,$g[0].name,$g.Count,($cpu | Measure-Object -Average).Average,($cpu | Measure-Object -Maximum).Maximum,($mem | Measure-Object -Minimum).Minimum,($mem | Measure-Object -Average).Average,($mem | Measure-Object -Maximum).Maximum,(($mem | Select-Object -First $k | Measure-Object -Average).Average),(($mem | Select-Object -Last $k | Measure-Object -Average).Average)
}
"--- host commit MB first/last: " + (($m | Where-Object scope -eq 'host' | Select-Object -First 1).extra) + ' / ' + (($m | Where-Object scope -eq 'host' | Select-Object -Last 1).extra)
"--- containers"; crictl ps -a 2>&1 | ForEach-Object { if ($_ -match '^(\S+)\s+\S+\s+(.+?ago)\s+(\S+)\s+(\S+)\s+(\d+)') { "  {0} {1,-9} {2,-8} attempt={3} created {4}" -f $Matches[1].Substring(0,8),$Matches[4],$Matches[3],$Matches[5],$Matches[2] } }
"--- camgrab"; $f = Get-ChildItem "C:\var\log\pods\default_camgrab-*\camgrab\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
$l = Get-Content $f.FullName | ForEach-Object { ($_ -replace '^\S+ \S+ \S+ ','') }
$l | Select-String 'camera|error' | Select-Object -Last 6 | ForEach-Object { '  ' + $_.Line }
'  ' + ($l | Select-Object -Last 1)
"--- camsim"; $f = Get-ChildItem "C:\var\log\pods\default_camsim-*\camsim\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
$l = Get-Content $f.FullName | ForEach-Object { ($_ -replace '^\S+ \S+ \S+ ','') }
'  ' + ($l | Select-String 'streamed' | Select-Object -Last 1).Line; "  tracebacks: $(($l | Select-String 'Traceback').Count)  slow-send warnings: $(($l | Select-String 'took').Count)"
"--- ovms errors in log: " + ((Get-ChildItem "C:\var\log\pods\default_ovms-*\ovms\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1 | Get-Content | Select-String '\]\[error\]').Count)
"--- edgecore/containerd restarts: edgecore pid start $((Get-Process edgecore).StartTime.ToString('T')), containerd $((Get-Process containerd).StartTime.ToString('T')), boot $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('T'))"
