# Per logical CPU: utilisation and performance (% of nominal frequency), 5 x 2 s average. Cores 0-11 = 6 P-cores with HT, 12-15 = E-cores.
$s = Get-Counter '\Processor Information(*)\% Processor Utility','\Processor Information(*)\% Processor Performance','\Processor Information(*)\% Processor Time' -SampleInterval 2 -MaxSamples 5
$agg = @{}
$s | % { $_.CounterSamples } | ? { $_.InstanceName -notmatch 'total' } | % { $k = $_.InstanceName + '|' + ($_.Path -replace '.*\\',''); $agg[$k] = [double]$agg[$k] + $_.CookedValue/5 }
0..15 | % { "cpu{0,2}  time {1,5:n0} %  utility {2,5:n0} %  perf {3,5:n0} %" -f $_, $agg["0,$_|% processor time"], $agg["0,$_|% processor utility"], $agg["0,$_|% processor performance"] }
powercfg /list
"defender realtime: " + (Get-MpPreference).DisableRealtimeMonitoring + "  exclusions: " + ((Get-MpPreference).ExclusionPath -join ';')
"python priority/affinity:"; Get-Process python | % { "{0} si={1} prio={2} aff=0x{3:x}" -f $_.Id, $_.SI, $_.PriorityClass, [int64]$_.ProcessorAffinity }
