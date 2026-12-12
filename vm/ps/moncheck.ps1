$m = Import-Csv C:\ke\mon.csv
"rows $($m.Count)  first $($m[0].time) last $($m[-1].time)"
"--- camsim / host around the failure"
$m | Where-Object { $_.time -ge '2026-12-12T20:02:00' -and $_.time -le '2026-12-12T20:08:30' -and ($_.name -in 'camsim','total','camgrab','ovms') } | ForEach-Object { "{0} {1,-9} {2,-8} cpu={3,5} mem={4,6} {5}" -f $_.time.Substring(11),$_.scope,$_.name,$_.cpu_pct,$_.mem_mb,$_.extra }
"--- camsim before reboot (every 10th)"
$c = $m | Where-Object { $_.name -eq 'camsim' -and $_.time -lt '2026-12-12T20:01:00' }; for ($i=0; $i -lt $c.Count; $i+=6) { "{0} mem={1} cpu={2}" -f $c[$i].time.Substring(11),$c[$i].mem_mb,$c[$i].cpu_pct }
"--- errors"; ($m | Where-Object scope -eq 'error' | Select-Object -Last 3 | ForEach-Object { $_.time + ' ' + $_.extra })
"pagefile: " + ((Get-CimInstance Win32_PageFileUsage | ForEach-Object { "$($_.Name) alloc=$($_.AllocatedBaseSize)MB peak=$($_.PeakUsage)MB" }) -join '; ')
