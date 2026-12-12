foreach ($n in 'camsim','camgrab') {
  "=== $n"
  $f = Get-ChildItem "C:\var\log\pods\default_$n-*\$n\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
  Get-Content $f.FullName -Tail 14 | ForEach-Object { $s = ($_ -replace '^\S+ \S+ \S+ ',''); if ($s.Length -gt 260) { $s.Substring(0,260) } else { $s } }
}
