$env:CONTAINERD_NAMESPACE='k8s.io'
"vm time $(Get-Date -Format T)  boot $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('T'))  edgecore=$((Get-Service edgecore).Status) containerd=$((Get-Service containerd).Status)"
"cloud reachable (10000): " + (Test-NetConnection 192.168.4.51 -Port 10000 -WarningAction SilentlyContinue).TcpTestSucceeded
crictl ps -a 2>&1 | ForEach-Object { if ($_ -match '^(\S+)\s+\S+\s+(.+?ago)\s+(\S+)\s+(\S+)\s+(\d+)') { "  {0} {1,-9} {2,-8} attempt={3} created {4}" -f $Matches[1].Substring(0,8),$Matches[4],$Matches[3],$Matches[5],$Matches[2] } }
$f = Get-ChildItem "C:\var\log\pods\default_camgrab-*\camgrab\*.log" | Sort-Object LastWriteTime | Select-Object -Last 1
Get-Content $f.FullName -Tail 2 | ForEach-Object { '  ' + ($_ -replace '^\S+ \S+ \S+ ','') }
