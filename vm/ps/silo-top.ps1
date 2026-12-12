$a = Get-Process | Where-Object { $_.SI -gt 1 } | Select-Object Id,Name,SI,CPU
Start-Sleep 10
$b = Get-Process | Where-Object { $_.SI -gt 1 }
$r = $b | ForEach-Object { $p=$_; $o=$a | Where-Object Id -eq $p.Id; [pscustomobject]@{SI=$p.SI;Name=$p.Name;Id=$p.Id;CpuPct=if($o){[math]::Round(($p.CPU-$o.CPU)/10*100,1)}else{0};PrivMB=[int]($p.PrivateMemorySize64/1MB);WSMB=[int]($p.WS/1MB);Cmd=''} }
$r | Sort-Object CpuPct -Descending | Select-Object -First 8 | Format-Table -AutoSize | Out-String -Width 200
"--- per session: main proc, total private MB, total CPU% of one core"
$r | Group-Object SI | ForEach-Object { "{0,3} {1,-12} priv={2,5} MB  cpu={3,6}%  procs={4}  top: {5}" -f $_.Name, (($_.Group | Where-Object Name -in 'python','ovms','powershell','pause' | Select-Object -First 1).Name), ($_.Group | Measure-Object PrivMB -Sum).Sum, ($_.Group | Measure-Object CpuPct -Sum).Sum, $_.Count, (($_.Group | Sort-Object PrivMB -Descending | Select-Object -First 3 | ForEach-Object { "$($_.Name)=$($_.PrivMB)" }) -join ' ') }
"--- top cpu process command lines"
$r | Sort-Object CpuPct -Descending | Select-Object -First 3 | ForEach-Object { $c = (Get-CimInstance Win32_Process -Filter "ProcessId=$($_.Id)").CommandLine; "$($_.Name) $($_.Id): $c" }
