# SPIRE agent: service state, recovery settings, last output lines and service events.
param([int]$Lines = 12, [string]$Match = '.', [int]$Minutes = 60)
"service: $((Get-Service spire-agent).Status)"
(sc.exe qfailure spire-agent | Select-String 'RESET|RESTART|FAILURE') | ForEach-Object { "  $($_.Line.Trim())" }
(sc.exe qfailureflag spire-agent | Select-String 'FLAG') | ForEach-Object { "  $($_.Line.Trim())" }
$f = Join-Path 'C:\var\log\spire' ('agent' + '.log')
Get-Content $f -Tail 300 | Select-String $Match | Select-Object -Last $Lines | ForEach-Object { $_.Line.Substring(0, [math]::Min(330, $_.Line.Length)) }
Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'Service Control Manager'; StartTime = (Get-Date).AddMinutes(-$Minutes) } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match 'spire' } | Sort-Object TimeCreated | Select-Object -Last 6 | ForEach-Object { "$($_.TimeCreated.ToString('T')) [$($_.Id)] $($_.Message.Substring(0, [math]::Min(200, $_.Message.Length)) -replace '\s+', ' ')" }
