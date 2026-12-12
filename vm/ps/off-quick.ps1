$env:CONTAINERD_NAMESPACE='k8s.io'
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$run = @(crictl ps --state Running -o json | ConvertFrom-Json).containers
$late = ($run | ForEach-Object { [DateTimeOffset]::FromUnixTimeMilliseconds([long]($_.createdAt / 1e6)).LocalDateTime } | Sort-Object | Select-Object -Last 1)
$sw = (Get-HnsNetwork | ForEach-Object { "$($_.Name)=$((($_.Subnets | ForEach-Object { $_.AddressPrefix }) -join ','))" }) -join '  '
"running=$($run.Count) [$((($run | ForEach-Object { $_.metadata.name }) | Sort-Object) -join ',')] boot=$($boot.ToString('T')) last_container_created=+$([int](($late - $boot).TotalSeconds))s cloud=$((Test-NetConnection 192.168.4.51 -Port 10000 -WarningAction SilentlyContinue).TcpTestSucceeded) | $sw"
