# Non-destructive preparation on the running Home installation: export its drivers.
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Force C:\ke\drivers | Out-Null
dism /online /export-driver /destination:C:\ke\drivers | Select-Object -Last 3
"driver packages: " + (Get-ChildItem C:\ke\drivers -Directory).Count
"{0:n0} MB" -f ((Get-ChildItem C:\ke\drivers -Recurse -File | Measure-Object Length -Sum).Sum/1MB)
Get-ChildItem C:\ke\drivers -Recurse -Filter *.inf | Select-String -Pattern '^\s*Class\s*=\s*(\w+)' | % { $_.Matches[0].Groups[1].Value } | Group-Object | Sort-Object Count -Descending | Select-Object -First 12 | % { "$($_.Name) $($_.Count)" }
