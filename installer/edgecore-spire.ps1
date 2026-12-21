#requires -RunAsAdministrator
<#
  Switches EdgeCore from the token-issued node certificate to the one SPIRE keeps in
  C:\etc\kubeedge\spire (spire-agent.ps1 -Helper), and back.

    edgecore-spire.ps1 -Enable      use the SPIRE certificate, no join token, no own rotation
    edgecore-spire.ps1 -Disable     restore the configuration saved by -Enable
    edgecore-spire.ps1              show the current state
    edgecore-spire.ps1 -Enable -NoReloadTask     (for tests) without the restart-on-renewal task

  -Enable also registers the task edgecore-cert-reload (every 5 minutes, SYSTEM): it restarts the
  edgecore service when the certificate file is newer than the running process. EdgeCore reads the
  file again at every reconnect of its main channel, but its stream tunnel (kubectl logs/exec) loads
  the certificate once at start and would keep presenting the expired one. Containers keep running
  across an EdgeCore restart.

  -Enable keeps edgecore.yaml.bak-token (it contains the join token) and the old certificate
  directory; both are made readable by SYSTEM and Administrators only. The old certificate stays
  valid at CloudHub until it expires (KubeEdge has no revocation): delete
  C:\etc\kubeedge\certs\server.key once the node runs well on the SPIRE certificate.
#>
param([switch]$Enable, [switch]$Disable, [switch]$NoReloadTask, [string]$SvidDir = 'C:\etc\kubeedge\spire')
$ErrorActionPreference = 'Stop'
$cfg = 'C:\etc\kubeedge\config\edgecore.yaml'
$bak = "$cfg.bak-token"
$reload = 'C:\Program Files\spire\conf\edgecore-reload.ps1'
$task = 'edgecore-cert-reload'

function Protect-Dir([string]$path) {
    icacls $path /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' /Q | Out-Null
    if (Get-ChildItem $path -Force -ErrorAction SilentlyContinue) { icacls "$path\*" /reset /T /Q | Out-Null }
}
function Restart-EdgeCore {
    # Restart-Service starts the new process before the old one has let go: that first start dies and
    # Windows restarts the service 10-60 s later. Stop, wait for the process to exit, then start.
    Stop-Service edgecore -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 60 -and (Get-Process edgecore -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep 3
    Start-Service edgecore
}
function Show-State {
    $t = Get-Content $cfg
    ($t | Select-String 'tlsCertFile|tlsTunnelCertFile|rotateCertificates').Line | ForEach-Object { "  $($_.Trim())" }
    $tok = (($t | Select-String '^\s*token:').Line -replace '^\s*token:\s*', '').Trim().Trim('"').Trim("'")
    "  token in edgecore.yaml: " + $(if ($tok) { 'present' } else { 'empty' })
    "  edgecore service: $((Get-Service edgecore).Status)"
    $st = Get-ScheduledTask $task -ErrorAction SilentlyContinue
    "  reload task: $(if ($st) { $st.State } else { 'not installed' })"
}

if ($Enable) {
    foreach ($f in 'server.crt', 'server.key') { if (-not (Test-Path "$SvidDir\$f")) { throw "missing $SvidDir\$f (run spire-agent.ps1 -Helper first)" } }
    $src = if (Test-Path $bak) { $bak } else { $cfg }
    $node = ((Get-Content $src | Select-String '^\s*hostnameOverride:\s*(\S+)').Matches | Select-Object -First 1).Groups[1].Value
    $crt = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 "$SvidDir\server.crt"
    if ($node -and $crt.Subject -notmatch "CN=system:node:$node(,|$)") { throw "certificate subject '$($crt.Subject)' is not for node '$node'; EdgeCore would refuse it" }
    if (-not (Test-Path $bak)) { Copy-Item $cfg $bak }
    $old = 'C:\\etc\\kubeedge\\certs\\server\.(crt|key)'
    $t = Get-Content $cfg | ForEach-Object {
        $l = $_ -replace $old, ("$SvidDir\server." + '$1')
        $l = $l -replace '^(\s*rotateCertificates:\s*)true', '$1false'
        $l -replace '^(\s*token:\s*).*$', '$1""'
    }
    Set-Content $cfg $t -Encoding ascii
    Protect-Dir 'C:\etc\kubeedge\config'; Protect-Dir 'C:\etc\kubeedge\certs'; Protect-Dir $SvidDir

    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    if (-not $NoReloadTask) {
        # restart EdgeCore after a renewal (see the header); 20 s so that certificate and key are both written
        @"
`$crt = Get-Item '$SvidDir\server.crt' -ErrorAction SilentlyContinue
`$p = Get-Process edgecore -ErrorAction SilentlyContinue | Select-Object -First 1
if (`$crt -and `$p -and `$crt.LastWriteTime -gt `$p.StartTime -and ((Get-Date) - `$crt.LastWriteTime).TotalSeconds -gt 20) {
    `$started = `$p.StartTime.ToString('s')
    Stop-Service edgecore -Force -ErrorAction SilentlyContinue
    for (`$i = 0; `$i -lt 60 -and (Get-Process edgecore -ErrorAction SilentlyContinue); `$i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep 3
    Start-Service edgecore
    Add-Content 'C:\var\log\spire\edgecore-reload.txt' "`$(Get-Date -Format s) edgecore restarted: certificate of `$(`$crt.LastWriteTime.ToString('s')) is newer than the process (`$started)"
}
"@ | Set-Content $reload -Encoding ascii
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$reload`""
        $every = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5)
        $boot = New-ScheduledTaskTrigger -AtStartup
        $boot.Repetition = $every.Repetition
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 3) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $task -Action $act -Trigger $every, $boot -Settings $set -User SYSTEM -RunLevel Highest -Force | Out-Null
    }
    Restart-EdgeCore
    Start-Sleep 15
} elseif ($Disable) {
    if (-not (Test-Path $bak)) { throw "no $bak to restore" }
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    Copy-Item $bak $cfg -Force
    Restart-EdgeCore
    Start-Sleep 15
}
Show-State
