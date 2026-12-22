# Negative tests on the node (administrator, but not SYSTEM).
param([string]$Gateway = '192.168.4.51')
$ErrorActionPreference = 'Continue'
"running as $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"
'## KubeEdge node certificate (C:\etc\kubeedge\certs) straight at the gateway'
& C:\ke\spire\tlscheck.exe -addr "${Gateway}:11000" -ca C:\ke\spire\spire-root.crt -cert C:\etc\kubeedge\certs\server.crt -key C:\etc\kubeedge\certs\server.key 2>&1 | ForEach-Object { "$_" }
'## the same certificate straight at CloudCore'
& C:\ke\spire\tlscheck.exe -addr "${Gateway}:10000" -ca C:\etc\kubeedge\ca\rootCA.crt -cert C:\etc\kubeedge\certs\server.crt -key C:\etc\kubeedge\certs\server.key 2>&1 | ForEach-Object { "$_" }
foreach ($exe in 'C:\Program Files\spire\bin\ghostunnel.exe', 'C:\ke\spire\ghostunnel.exe') {
    "## identity from the SPIRE agent for $exe started by this user"
    & $exe client --use-workload-api-addr 'npipe:spire-agent\public\api' --use-workload-api-timeout 4s --listen 127.0.0.1:19000 --target "${Gateway}:11002" --verify-uri spiffe://kubeedge.lab/ghostunnel/cloudcore 2>&1 |
        ForEach-Object { "$_" } | Where-Object { $_ -match 'error|denied|unable' } | Select-Object -Last 2
}
