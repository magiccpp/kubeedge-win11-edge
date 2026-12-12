$f = Get-ChildItem "C:\var\log\pods\default_camsim-*\camsim\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
$l = Get-Content $f.FullName | ForEach-Object { ($_ -replace '^\S+ \S+ \S+ ','') }
$i = ($l | Select-String -Pattern 'Traceback|Error|Exception' | Select-Object -First 1).LineNumber
"first error line: $i"
if ($i) { $l[([Math]::Max(0,$i-6))..([Math]::Min($l.Count-1,$i+22))] }
"--- streamed lines"; $l | Select-String 'streamed' | Select-Object -Last 3 | ForEach-Object { $_.Line }
