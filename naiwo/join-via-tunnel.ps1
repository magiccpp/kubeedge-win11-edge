# Test: can a node without a certificate join through the tunnel? EdgeCore starts with no node key and a
# token (from -TokenFile, never printed), fetches CA and certificate from 127.0.0.1:10002. Afterwards the
# original key pair and configuration are put back and the token file is deleted.
param([string]$TokenFile = 'C:\ke\token-test.txt')
$ErrorActionPreference = 'Stop'
$cfg = 'C:\etc\kubeedge\config\edgecore.yaml'; $certs = 'C:\etc\kubeedge\certs'; $keep = 'C:\etc\kubeedge\config\join-test-keep'
function Cycle([scriptblock]$between) {
    Stop-Service edgecore -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 60 -and (Get-Process edgecore -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep 3; & $between; Start-Service edgecore
}
function Cert { $c = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 "$certs\server.crt"; "$($c.Subject), from $($c.NotBefore.ToString('s')), serial ...$($c.SerialNumber.Substring($c.SerialNumber.Length - 6))" }
"before: $(Cert)"
New-Item -ItemType Directory -Force $keep | Out-Null          # inherits SYSTEM + Administrators only
Copy-Item $cfg, "$certs\server.crt", "$certs\server.key" $keep -Force
try {
    $tok = (Get-Content $TokenFile -Raw).Trim()
    Cycle { Remove-Item "$certs\server.crt", "$certs\server.key"
        (Get-Content $cfg) -replace '^(\s*token:\s*).*$', ('${1}' + $tok) | Set-Content $cfg -Encoding ascii }
    for ($i = 0; $i -lt 30 -and -not (Test-Path "$certs\server.key"); $i++) { Start-Sleep 1 }
    Start-Sleep 12
    "joined: $(if (Test-Path "$certs\server.crt") { Cert } else { 'NO certificate' }), after $i s"
    $ids = (Get-Process edgecore).Id
    "edgecore connected to: " + ((Get-NetTCPConnection -State Established -OwningProcess $ids | Where-Object RemotePort -in 10000, 10004 | ForEach-Object { "$($_.RemoteAddress):$($_.RemotePort)" }) -join ' ')
} finally {
    Cycle { Copy-Item "$keep\server.crt", "$keep\server.key" $certs -Force; Copy-Item "$keep\edgecore.yaml" $cfg -Force }
    Remove-Item $keep -Recurse -Force; Remove-Item $TokenFile -Force -ErrorAction SilentlyContinue
    "restored: $(Cert)"
}
