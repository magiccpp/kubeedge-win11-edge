$env:CONTAINERD_NAMESPACE='k8s.io'
crictl ps -a 2>&1 | Out-String -Width 250
Get-ChildItem C:\var\log\pods -Recurse -File | Select-Object FullName,Length,LastWriteTime | Format-Table -AutoSize | Out-String -Width 300
$f = Get-ChildItem C:\var\log\pods -Recurse -File | Where-Object FullName -match 'ovms' | Sort-Object LastWriteTime | Select-Object -Last 1
if ($f) { Get-Content $f.FullName -Tail 50 | ForEach-Object { $s = ($_ -replace '^\S+ \S+ \S+ ',''); if ($s.Length -gt 230) { $s.Substring(0,230) } else { $s } } }
