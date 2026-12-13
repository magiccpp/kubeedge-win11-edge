# Top CPU consumers over 10 s (all sessions), power plan, last monitor sample.
$a = @{}; Get-Process | % { $a[$_.Id] = $_.CPU }
Start-Sleep 10
Get-Process | % { [pscustomobject]@{ name=$_.Name; id=$_.Id; si=$_.SI; cores=[math]::Round(($_.CPU - [double]$a[$_.Id])/10,2); ws=[int]($_.WS/1MB) } } | Sort-Object cores -Descending | Select-Object -First 14 | Format-Table -AutoSize | Out-String -Width 200
powercfg /getactivescheme
(Get-CimInstance Win32_Processor | Select-Object Name,CurrentClockSpeed,MaxClockSpeed,NumberOfCores,NumberOfLogicalProcessors | Format-List | Out-String).Trim()
$t = (Get-Content C:\ke\mon.csv -Tail 1).Split(',')[0]; Get-Content C:\ke\mon.csv | Select-String $t | % { $_.Line }
