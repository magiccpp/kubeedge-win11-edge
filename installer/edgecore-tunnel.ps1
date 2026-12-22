#requires -RunAsAdministrator
<#
  Points EdgeCore at the local Ghostunnel listeners (ghostunnel.ps1) instead of CloudCore, and back.

    edgecore-tunnel.ps1 -Enable                          cloud addresses -> 127.0.0.1
    edgecore-tunnel.ps1 -Disable -Cloud 192.168.4.51     connect directly again (only works when the
                                                         cloud side allows it: ke-port-guard.sh off)
    edgecore-tunnel.ps1                                  state

  EdgeCore keeps its ordinary KubeEdge certificate (C:\etc\kubeedge\certs) for the TLS session inside
  the tunnel, with its own yearly rotation. That key alone opens nothing: CloudCore is only reachable
  through the gateway, which wants the TPM-attested certificate. -Enable also cleans up the earlier
  variant that wrote SPIRE certificates to files (spiffe-helper, the task that restarted EdgeCore).
#>
param([switch]$Enable, [switch]$Disable, [string]$Cloud)
$ErrorActionPreference = 'Stop'
$cfg = 'C:\etc\kubeedge\config\edgecore.yaml'

# keadm creates C:\etc\kubeedge and C:\usr\local\bin with the rights of C:\, where every local user may
# change files: the CA file, the token file below, and the program that runs as SYSTEM
function Protect-Dir([string]$path, [string[]]$extra = @()) {
    icacls $path /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' @extra /Q | Out-Null
    icacls "$path\*" /reset /T /Q | Out-Null
}
function Restart-EdgeCore {
    # not Restart-Service: its start comes before the old process has let go and dies
    Stop-Service edgecore -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 60 -and (Get-Process edgecore -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep 3
    Start-Service edgecore
}

if ($Enable) {
    foreach ($p in 10000, 10002, 10004) {
        if (-not (Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort $p -ErrorAction SilentlyContinue)) { throw "nothing listens on 127.0.0.1:${p}: run ghostunnel.ps1 first" }
    }
    if (-not (Test-Path C:\etc\kubeedge\certs\server.key)) { throw 'no C:\etc\kubeedge\certs\server.key' }
    $t = Get-Content $cfg | ForEach-Object {
        $l = $_ -replace '^(\s*(?:server|httpServer):\s*(?:https://)?)[\w.\-]+(:1000[024])\s*$', '${1}127.0.0.1$2'
        $l = $l -replace 'C:\\etc\\kubeedge\\spire\\server\.', 'C:\etc\kubeedge\certs\server.'
        $l = $l -replace '^(\s*rotateCertificates:\s*)false', '$1true'
        $l -replace '^(\s*token:\s*).*$', '$1""'          # used at the first join only
    }
    Set-Content $cfg $t -Encoding ascii
    # keadm leaves the join token here, and EdgeCore prefers it to the one in edgecore.yaml
    Remove-Item C:\etc\kubeedge\bootstrap-edgecore.conf -Force -ErrorAction SilentlyContinue
    Protect-Dir C:\etc\kubeedge
    Protect-Dir C:\usr\local\bin 'BUILTIN\Users:(OI)(CI)RX'
    foreach ($n in 'edgecore-cert-reload', 'spiffe-helper') {
        Stop-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue
    }
    Get-Process spiffe-helper -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 1
    Remove-Item 'C:\Program Files\spire\bin\spiffe-helper.exe', 'C:\Program Files\spire\conf\helper.conf', 'C:\Program Files\spire\conf\edgecore-reload.ps1' -Force -ErrorAction SilentlyContinue
    Remove-Item C:\etc\kubeedge\spire -Recurse -Force -ErrorAction SilentlyContinue
    Restart-EdgeCore
    Start-Sleep 10
} elseif ($Disable) {
    if (-not $Cloud) { throw 'give -Cloud <address of CloudCore>' }
    $t = Get-Content $cfg | ForEach-Object { $_ -replace '^(\s*(?:server|httpServer):\s*(?:https://)?)127\.0\.0\.1(:1000[024])\s*$', ('${1}' + $Cloud + '$2') }
    Set-Content $cfg $t -Encoding ascii
    Restart-EdgeCore
    Start-Sleep 10
}
$t = Get-Content $cfg
($t | Select-String ':1000[024]\b|tlsCertFile: .*certs|tlsTunnelCertFile|rotateCertificates').Line | Select-Object -Unique | ForEach-Object { "  $($_.Trim())" }
$tok = (($t | Select-String '^\s*token:').Line -replace '^\s*token:\s*', '').Trim().Trim('"').Trim("'")
"  token in edgecore.yaml: " + $(if ($tok) { 'present' } else { 'empty' })
"  edgecore service: $((Get-Service edgecore).Status)"
