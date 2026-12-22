# Lines of the EdgeCore output that match a pattern (tokens masked): ec-grep.ps1 -Pattern 'certif|panic' -Last 20
param([string]$Pattern = 'certif|token|panic', [int]$Last = 20, [int]$Tail = 6000)
$f = Get-ChildItem C:\var\log\kubeedge -File | Where-Object Name -match '^edgecore' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
"$($f.Name)"
Get-Content $f.FullName -Tail $Tail | Where-Object { $_ -match $Pattern } | Select-Object -Last $Last |
    ForEach-Object { $l = $_ -replace '[A-Za-z0-9_\-]{30,}(\.[A-Za-z0-9_\-]+)*', '<masked>'; $l.Substring(0, [math]::Min(260, $l.Length)) }
