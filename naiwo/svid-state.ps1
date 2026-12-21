# State of the SPIRE-issued node certificate and of the processes that use it.
param([int]$Lines = 3)
$d = 'C:\etc\kubeedge\spire'
$c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 "$d\server.crt"
"now                $(Get-Date -Format s)"
"certificate        $($c.Subject)  serial ...$($c.SerialNumber.Substring($c.SerialNumber.Length - 8))"
"  valid            $($c.NotBefore.ToString('s')) .. $($c.NotAfter.ToString('s'))  ($([int]($c.NotAfter - (Get-Date)).TotalSeconds) s left)"
"  file written     $((Get-Item "$d\server.crt").LastWriteTime.ToString('s'))"
$p = Get-Process edgecore -ErrorAction SilentlyContinue | Select-Object -First 1
"edgecore           pid $($p.Id) started $($p.StartTime.ToString('s'))  service $((Get-Service edgecore).Status)"
"spire-agent        $((Get-Service spire-agent).Status);  helper task $((Get-ScheduledTask spiffe-helper).State), process $(@(Get-Process spiffe-helper -ErrorAction SilentlyContinue).Count)"
$r = 'C:\var\log\spire\edgecore-reload.txt'
if (Test-Path $r) { "reloads            $(@(Get-Content $r).Count) in total; last:"; Get-Content $r -Tail $Lines | ForEach-Object { "  $_" } }
$h = Join-Path 'C:\var\log\spire' ('helper' + '.log')
"helper output, last ${Lines}:"; Get-Content $h -Tail $Lines | ForEach-Object { "  " + $_.Substring(0, [math]::Min(170, $_.Length)) }
