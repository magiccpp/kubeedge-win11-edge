$p = 'C:\etc\kubeedge\config\edgecore.yaml'
$y = Get-Content $p -Raw
"before: " + (($y -split "`n") | Select-String 'runtimeRequestTimeout' | Out-String).Trim()
$y = $y -replace 'runtimeRequestTimeout: \S+', 'runtimeRequestTimeout: 5m0s'
[IO.File]::WriteAllText($p, $y, (New-Object Text.UTF8Encoding($false)))
"after:  " + ((Get-Content $p) | Select-String 'runtimeRequestTimeout' | Out-String).Trim()
Restart-Service edgecore; Start-Sleep 8; (Get-Service edgecore).Status
