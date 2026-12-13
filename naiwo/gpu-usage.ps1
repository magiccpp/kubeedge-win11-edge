"== adapter LUIDs (registry)"
Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\DirectX' -ErrorAction SilentlyContinue | % { $p = Get-ItemProperty $_.PSPath; if ($p.Description) { "{0}  luid=0x{1:x8}  vendor=0x{2:x4} dedicatedMB={3}" -f $p.Description, $p.AdapterLuid, $p.VendorId, [int]($p.DedicatedVideoMemory/1MB) } }
$ovms = Get-Process ovms | Select-Object -First 1
$c0 = $ovms.CPU; $t0 = Get-Date
$sum=@{}; $n=0
1..20 | % { $n++; (Get-Counter '\GPU Engine(*)\Utilization Percentage').CounterSamples | ? { $_.CookedValue -gt 0 } | % { $sum[$_.InstanceName] = [double]$sum[$_.InstanceName] + $_.CookedValue } }
$ovms.Refresh(); $dt = ((Get-Date)-$t0).TotalSeconds
"== ovms cpu: {0:n1} cpu-s in {1:n0} s = {2:n2} cores" -f ($ovms.CPU-$c0), $dt, (($ovms.CPU-$c0)/$dt)
"== non-zero engines"; $sum.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 10 | % { "{0}  avg {1:n2} %" -f $_.Key, ($_.Value/$n) }
"== modules loaded in ovms"
$ovms.Modules | ? { $_.ModuleName -match 'opencl|igdrcl|nvopencl|nvcuda|igd|openvino_intel|ze_|igc' } | % { "$($_.ModuleName)  $($_.FileName)" }
"== ovms gpu memory per adapter"
(Get-Counter '\GPU Process Memory(*)\Shared Usage','\GPU Process Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue).CounterSamples | ? { $_.InstanceName -match "pid_$($ovms.Id)_" -and $_.CookedValue -gt 0 } | % { "{0} {1} {2:n0} MB" -f $_.InstanceName, ($_.Path -replace '.*\\',''), ($_.CookedValue/1MB) }
