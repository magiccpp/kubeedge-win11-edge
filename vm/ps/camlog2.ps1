$f = Get-ChildItem "C:\var\log\pods\default_camgrab-*\camgrab\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
"=== camgrab $($f.Name)"; Get-Content $f.FullName | ForEach-Object { ($_ -replace '^\S+ \S+ \S+ ','') } | Select-Object -Last 16 | ForEach-Object { if ($_.Length -gt 250) { $_.Substring(0,250) } else { $_ } }
$f = Get-ChildItem "C:\var\log\pods\default_camsim-*\camsim\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
"=== camsim $($f.Name) $([int]($f.Length/1KB)) KB"
$l = Get-Content $f.FullName | ForEach-Object { ($_ -replace '^\S+ \S+ \S+ ','') }
"lines $($l.Count); resent lines: $(($l | Select-String 'resent block').Count); took: $(($l | Select-String 'took').Count)"
$l | Where-Object { $_ -notmatch 'resent block|took .* ms to send' } | Select-Object -Last 30
