# Service Control Manager and application-error events about EdgeCore, and the output around each start.
param([int]$Minutes = 40)
$since = (Get-Date).AddMinutes(-$Minutes)
Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'Service Control Manager'; StartTime = $since } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match 'edgecore' } | Sort-Object TimeCreated | ForEach-Object { "$($_.TimeCreated.ToString('T')) [$($_.Id)] $($_.Message.Substring(0, [math]::Min(210, $_.Message.Length)) -replace '\s+', ' ')" }
Get-WinEvent -FilterHashtable @{LogName = 'Application'; StartTime = $since } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match 'edgecore' } | Sort-Object TimeCreated | ForEach-Object { "$($_.TimeCreated.ToString('T')) app [$($_.Id)] $($_.Message.Substring(0, [math]::Min(210, $_.Message.Length)) -replace '\s+', ' ')" }
$f = Join-Path 'C:\var\log\kubeedge' ('edgecore' + '.log')
$all = Get-Content $f -Tail 6000
$idx = 0..($all.Count - 1) | Where-Object { $all[$_] -match '^Log file created at' }
"--- starts recorded in the output: $(($idx | ForEach-Object { $all[$_] -replace 'Log file created at: ', '' }) -join ' | ')"
foreach ($i in ($idx | Select-Object -Last 3)) {
    "--- around $($all[$i])"
    $all[([math]::Max(0, $i - 2))..([math]::Min($all.Count - 1, $i + 9))] | ForEach-Object { '  ' + $_.Substring(0, [math]::Min(200, $_.Length)) }
}
