# Last lines of the camera chain logs plus the monitor's GPU rows.
foreach ($n in 'camgrab','camsim') { "--- $n"; $f = Get-ChildItem "C:\var\log\pods\default_$n-*\*\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
  Get-Content $f.FullName -Tail 6 | ForEach-Object { '  ' + ($_ -replace '^\S+ \S+ \S+ ','') } }
"--- gpu"; Get-Content C:\ke\mon.csv | Select-String ',gpu,|,host,' | Select-Object -Last 6 | ForEach-Object { $_.Line }
