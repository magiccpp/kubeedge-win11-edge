#requires -RunAsAdministrator
<#
  Ghostunnel on a Windows edge node: one service per CloudCore port, listening on 127.0.0.1 and
  connecting to the Ghostunnel gateway on the cloud side with mTLS. Certificate, key and trusted CA
  come from the SPIRE agent (attested by this machine's TPM), stay in memory and are renewed there:
  no key file, and no restart when the certificate changes.

    ghostunnel.ps1 -Gateway 192.168.4.51       install / update
    ghostunnel.ps1                             state
    ghostunnel.ps1 -Remove

  Before running: spire-agent.ps1 has installed the agent, ghostunnel.exe (release v1.12.0) is in
  -Source, and the node is registered (nuc2/spire-node.sh <node>).
#>
param(
    [string]$Gateway,
    [int]$PortOffset = 1000,          # gateway port = CloudCore port + offset
    [string]$ServerId = 'spiffe://kubeedge.lab/ghostunnel/cloudcore',
    [string]$Source = 'C:\ke\spire',
    [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$ports = 10000, 10002, 10004          # CloudHub websocket, CloudHub https, stream tunnel
$bin = 'C:\Program Files\spire\bin\ghostunnel.exe'

function Remove-Tunnels {
    foreach ($p in $ports) {
        if (Get-Service "ghostunnel-$p" -ErrorAction SilentlyContinue) {
            # the service drains open connections for up to 5 minutes when stopped, so end the process
            sc.exe failureflag "ghostunnel-$p" 0 | Out-Null
            sc.exe failure "ghostunnel-$p" reset= 0 actions= '""' | Out-Null
            $id = (Get-CimInstance Win32_Service -Filter "Name='ghostunnel-$p'").ProcessId
            if ($id) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue; Start-Sleep 1 }
            & $bin service uninstall --service-name "ghostunnel-$p" | Out-Null
        }
    }
}

if ($Remove) {
    if ((Get-Content C:\etc\kubeedge\config\edgecore.yaml -ErrorAction SilentlyContinue) -match '127\.0\.0\.1:1000[024]\b') { throw 'EdgeCore still connects through the tunnel: run edgecore-tunnel.ps1 -Disable first' }
    Remove-Tunnels
    Remove-Item $bin -Force -ErrorAction SilentlyContinue
    'removed'
    exit 0
}
if ($Gateway) {
    if (-not (Get-Service spire-agent -ErrorAction SilentlyContinue)) { throw 'no SPIRE agent: run spire-agent.ps1 first' }
    if (-not (Test-Path "$Source\ghostunnel.exe")) { throw "missing $Source\ghostunnel.exe" }
    if (Test-Path $bin) { Remove-Tunnels }
    Copy-Item "$Source\ghostunnel.exe" $bin -Force
    icacls $bin /reset /Q | Out-Null
    foreach ($p in $ports) {
        $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $o = & $bin service install --service-name "ghostunnel-$p" -- client --eventlog `
            --use-workload-api-addr 'npipe:spire-agent\public\api' --use-workload-api-timeout 0 `
            --listen "127.0.0.1:$p" --target "${Gateway}:$($p + $PortOffset)" --skip-resolve --verify-uri $ServerId 2>&1
        $rc = $LASTEXITCODE; $ErrorActionPreference = $old
        if ($rc -ne 0) { throw "ghostunnel service install failed ($rc): $o" }
        # restart whenever the process ends, also when it stops itself with an error
        sc.exe failure "ghostunnel-$p" reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
        sc.exe failureflag "ghostunnel-$p" 1 | Out-Null
    }
    for ($i = 0; $i -lt 30 -and @(Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort $ports -ErrorAction SilentlyContinue).Count -lt $ports.Count; $i++) { Start-Sleep 1 }
}
foreach ($p in $ports) {
    $l = Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue | Select-Object -First 1
    "ghostunnel-$p  service $((Get-Service "ghostunnel-$p" -ErrorAction SilentlyContinue).Status)  listening on $(if ($l) { "$($l.LocalAddress):$($l.LocalPort)" } else { '-' })"
}
