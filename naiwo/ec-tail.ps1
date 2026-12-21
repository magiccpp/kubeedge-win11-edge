# Last lines of EdgeCore's output and the service state (token never shown).
param([int]$Lines = 15, [string]$Match = '.')
"service: $((Get-Service edgecore).Status)"
$f = Join-Path 'C:\var\log\kubeedge' ('edgecore' + '.log')
Get-Content $f -Tail 400 | Select-String $Match | Select-Object -Last $Lines | ForEach-Object { $_.Line.Substring(0, [math]::Min(260, $_.Line.Length)) -replace '(token["=: ]+)[A-Za-z0-9._-]{12,}', '$1<hidden>' }
Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'Service Control Manager'; StartTime = (Get-Date).AddMinutes(-10) } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match 'edgecore' } | Select-Object -First 4 | ForEach-Object { "$($_.TimeCreated.ToString('T')) $($_.Message.Substring(0, [math]::Min(200, $_.Message.Length)))" }
