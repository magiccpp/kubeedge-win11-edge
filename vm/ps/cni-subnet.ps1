$p = 'C:\Program Files\containerd\cni\conf\0-containerd-nat.conf'
$c = (Get-Content $p -Raw) -replace '172\.30\.0\.0/16','10.244.0.0/16' -replace '172\.30\.0\.1','10.244.0.1'
[IO.File]::WriteAllText($p, $c, (New-Object Text.UTF8Encoding($false))); Get-Content $p
Stop-Service edgecore -Force; Restart-Service containerd; Start-Service edgecore; Start-Sleep 5
"services: edgecore=$((Get-Service edgecore).Status) containerd=$((Get-Service containerd).Status) at $(Get-Date -Format T)"
