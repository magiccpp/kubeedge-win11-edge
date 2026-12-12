# Totals from C:\ke\mon.csv: KubeEdge-side processes, every container (silo session), and the host.
$m = Import-Csv C:\ke\mon.csv | Where-Object { $_.scope -ne 'error' }
$m = $m | Select-Object -Skip 40      # drop the first samples (deltas not yet valid)
"window $($m[0].time) .. $($m[-1].time)   cpu% is of the whole node (8 vCPU = 100 %)"
function Row($label, $g, $privCol) {
  $cpu = $g | ForEach-Object { [double]$_.cpu_pct }
  $ws = $g | ForEach-Object { if ($_.scope -eq 'session') { [double]([regex]::Match($_.extra,'ws_mb=(\d+)').Groups[1].Value) } else { [double]$_.mem_mb } }
  $pv = $g | ForEach-Object { if ($_.scope -eq 'session') { [double]$_.mem_mb } elseif ($_.extra -match 'private_mb=(\d+)') { [double]$Matches[1] } else { 0 } }
  [pscustomobject]@{ name=$label; cpu_avg=[math]::Round(($cpu|Measure-Object -Average).Average,2); cpu_max=[math]::Round(($cpu|Measure-Object -Maximum).Maximum,1); ws_avg=[int]($ws|Measure-Object -Average).Average; ws_max=[int]($ws|Measure-Object -Maximum).Maximum; private_avg=[int]($pv|Measure-Object -Average).Average; private_max=[int]($pv|Measure-Object -Maximum).Maximum }
}
$rows = @()
foreach ($p in 'edgecore','containerd','containerd-shim-runhcs-v1','win-accel-device-plugin') { $g = $m | Where-Object { $_.scope -eq 'hostproc' -and $_.name -eq $p }; if ($g) { $rows += Row "kubeedge: $p" $g } }
$ke = $rows
$sess = $m | Where-Object scope -eq 'session'
$byMain = $sess | Group-Object { [regex]::Match($_.extra,'main=(\S*)').Groups[1].Value + '|' + $_.name }
$cont = @()
foreach ($g in $byMain) { $main = $g.Name.Split('|')[0]; $si = $g.Name.Split('|')[1]; $cont += Row "container: $si ($main)" $g.Group }
$all = $ke + $cont
$all | Format-Table -AutoSize | Out-String -Width 200
function Sum($label, $r) { "{0,-34} cpu_avg={1,6:f2} %   ws_avg={2,5} MB   private_avg={3,5} MB" -f $label, ($r|Measure-Object cpu_avg -Sum).Sum, ($r|Measure-Object ws_avg -Sum).Sum, ($r|Measure-Object private_avg -Sum).Sum }
Sum 'SUM KubeEdge side (4 process groups)' $ke
Sum "SUM containers ($($cont.Count) silos incl. pause)" $cont
Sum 'SUM KubeEdge + all containers' $all
$h = $m | Where-Object scope -eq 'host'
"HOST total: cpu_avg={0:f1} % cpu_max={1:f1} %  used RAM avg={2:f0} MB max={3:f0} MB  ({4})" -f (($h|ForEach-Object{[double]$_.cpu_pct}|Measure-Object -Average).Average),(($h|ForEach-Object{[double]$_.cpu_pct}|Measure-Object -Maximum).Maximum),(($h|ForEach-Object{[double]$_.mem_mb}|Measure-Object -Average).Average),(($h|ForEach-Object{[double]$_.mem_mb}|Measure-Object -Maximum).Maximum),$h[-1].extra
$d = $m | Where-Object { $_.scope -eq 'hostproc' -and $_.name -eq 'MsMpEng' }; if ($d) { "Defender (MsMpEng): cpu_avg={0:f1} % ws_avg={1:f0} MB" -f (($d|ForEach-Object{[double]$_.cpu_pct}|Measure-Object -Average).Average),(($d|ForEach-Object{[double]$_.mem_mb}|Measure-Object -Average).Average) }
"--- crictl (working set per container, as kubelet sees it)"; $env:CONTAINERD_NAMESPACE='k8s.io'; crictl stats 2>&1 | Select-Object -Skip 0 | ForEach-Object { $_ -replace '\x1b\[[0-9;]*[A-Za-z]','' } | Out-String
$f = Get-ChildItem "C:\var\log\pods\default_camgrab-*\camgrab\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1; '  ' + ((Get-Content $f.FullName -Tail 1) -replace '^\S+ \S+ \S+ ','')
