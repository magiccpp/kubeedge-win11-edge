# EdgeCore connection evidence: start time, certificate lines in its output since the last start,
# token line state, and the certificate file it is configured to use.
$p = Get-Process edgecore -ErrorAction SilentlyContinue
"edgecore pid $($p.Id) started $($p.StartTime)"
$logfile = Join-Path 'C:\var\log\kubeedge' ('edgecore' + '.log')
$lines = Get-Content $logfile -Tail 4000
$start = ($lines | Select-String 'Version:|Starting module|start to' | Select-Object -Last 1)
$lines | Select-String 'certificate|certs|token|websocket|successfully|tunnel|edgestream|Reuse|panic' | Select-Object -Last 14 | ForEach-Object { $_.Line.Substring(0, [math]::Min(190, $_.Line.Length)) }
"--- token line: " + ((Get-Content C:\etc\kubeedge\config\edgecore.yaml | Select-String '^\s*token:').Line -replace '(token:\s*)(\S{4})\S+', '$1$2<hidden>')
$c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 'C:\etc\kubeedge\spire\server.crt'
"--- spire cert: $($c.Subject) issuer $($c.Issuer) until $($c.NotAfter)"
