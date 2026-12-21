#requires -RunAsAdministrator
<#
  SPIRE agent on a Windows edge node, attested by the node's TPM (tpm_devid), and a helper that keeps
  EdgeCore's node certificate up to date from it.

    spire-agent.ps1 -ServerAddress 192.168.4.51                 install / update and start the agent
    spire-agent.ps1 -ServerAddress ... -Helper                  also install the certificate helper task
    spire-agent.ps1 -Remove                                     remove agent, helper and files

  Before running: put into -Source (default C:\ke\spire)
    spire-agent.exe        from the SPIRE Windows release
    spiffe-helper.exe      built with spire/helper/build.sh (only for -Helper)
    devid\devid.crt.pem, devid.priv.blob, devid.pub.blob   from spire/devid (provisioning)
  Installs to C:\Program Files\spire, readable by SYSTEM and Administrators only.
#>
param(
    [string]$ServerAddress,
    [int]$ServerPort = 18081,
    [string]$TrustDomain = 'kubeedge.lab',
    [string]$TrustBundle = 'C:\etc\kubeedge\ca\rootCA.crt',
    [string]$Source = 'C:\ke\spire',
    [string]$SvidDir = 'C:\etc\kubeedge\spire',
    [switch]$Helper,
    [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$root = 'C:\Program Files\spire'
$logs = 'C:\var\log\spire'

function Protect-Dir([string]$path) {
    # SYSTEM and Administrators only on the directory; everything below inherits exactly that
    icacls $path /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' /Q | Out-Null
    if (Get-ChildItem $path -Force -ErrorAction SilentlyContinue) { icacls "$path\*" /reset /T /Q | Out-Null }
}

if ($Remove) {
    if ((Get-Content C:\etc\kubeedge\config\edgecore.yaml -ErrorAction SilentlyContinue) -match 'kubeedge\\spire\\server') { throw 'EdgeCore still uses the SPIRE certificate: run edgecore-spire.ps1 -Disable first' }
    Unregister-ScheduledTask -TaskName edgecore-cert-reload -Confirm:$false -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName spiffe-helper -Confirm:$false -ErrorAction SilentlyContinue
    Get-Process spiffe-helper -ErrorAction SilentlyContinue | Stop-Process -Force
    if (Get-Service spire-agent -ErrorAction SilentlyContinue) {
        Stop-Service spire-agent -Force -ErrorAction SilentlyContinue
        sc.exe delete spire-agent | Out-Null
    }
    Start-Sleep 2
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
    "removed (the DevID key blobs in $Source\devid and $SvidDir are left in place)"
    exit 0
}
if (-not $ServerAddress) { throw 'give -ServerAddress' }
foreach ($f in 'spire-agent.exe', 'devid\devid.crt.pem', 'devid\devid.priv.blob', 'devid\devid.pub.blob') {
    if (-not (Test-Path "$Source\$f")) { throw "missing $Source\$f" }
}

# files
if (Get-Service spire-agent -ErrorAction SilentlyContinue) {
    Stop-Service spire-agent -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 30 -and (Get-Process spire-agent -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
}
New-Item -ItemType Directory -Force "$root\bin", "$root\conf", "$root\devid", "$root\data", $logs | Out-Null
Protect-Dir $root
Copy-Item "$Source\spire-agent.exe" "$root\bin\" -Force
Copy-Item "$Source\devid\devid.crt.pem", "$Source\devid\devid.priv.blob", "$Source\devid\devid.pub.blob" "$root\devid\" -Force
Protect-Dir "$Source\devid"      # the staging copy of the key blobs is not for other local users either
$r = $root -replace '\\', '/'
@"
agent {
    data_dir = "$r/data"
    log_level = "INFO"
    log_file = "$($logs -replace '\\','/')/agent.log"
    server_address = "$ServerAddress"
    server_port = "$ServerPort"
    trust_domain = "$TrustDomain"
    trust_bundle_path = "$($TrustBundle -replace '\\','/')"
}

plugins {
    # the node proves who it is with a key that cannot leave its TPM
    NodeAttestor "tpm_devid" {
        plugin_data {
            devid_cert_path = "$r/devid/devid.crt.pem"
            devid_priv_path = "$r/devid/devid.priv.blob"
            devid_pub_path = "$r/devid/devid.pub.blob"
        }
    }
    # nothing of the agent's own identity is kept on disk: it attests again at every start
    KeyManager "memory" {
        plugin_data {}
    }
    WorkloadAttestor "windows" {
        plugin_data {
            discover_workload_path = true
        }
    }
}
"@ | Set-Content "$root\conf\agent.conf" -Encoding ascii
Protect-Dir $root

# service
if (-not (Get-Service spire-agent -ErrorAction SilentlyContinue)) {
    New-Service -Name spire-agent -DisplayName 'SPIRE Agent' -StartupType Automatic `
        -BinaryPathName "`"$root\bin\spire-agent.exe`" run -config `"$root\conf\agent.conf`"" | Out-Null
    sc.exe description spire-agent 'SPIFFE identity for this node, attested by its TPM' | Out-Null
}
# Restart whenever the process ends, also when it stops itself with an error: the agent exits when its
# own certificate has expired and the server cannot be reached (measured), and without the failure
# flag Windows leaves such a service stopped. The last action repeats: one attempt per minute.
sc.exe failure spire-agent reset= 86400 actions= restart/10000/restart/30000/restart/60000 | Out-Null
sc.exe failureflag spire-agent 1 | Out-Null
Start-Service spire-agent
Start-Sleep 8
"agent service: $((Get-Service spire-agent).Status)"
Get-Content "$logs\agent.log" -Tail 6 -ErrorAction SilentlyContinue

if ($Helper) {
    if (-not (Test-Path "$Source\spiffe-helper.exe")) { throw "missing $Source\spiffe-helper.exe" }
    Stop-ScheduledTask -TaskName spiffe-helper -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName spiffe-helper -Confirm:$false -ErrorAction SilentlyContinue
    Get-Process spiffe-helper -ErrorAction SilentlyContinue | Stop-Process -Force
    for ($i = 0; $i -lt 30 -and (Get-Process spiffe-helper -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep 1
    Copy-Item "$Source\spiffe-helper.exe" "$root\bin\" -Force
    New-Item -ItemType Directory -Force $SvidDir | Out-Null
    Protect-Dir $SvidDir
    @"
agent_address = "spire-agent\\public\\api"
cert_dir = "$($SvidDir -replace '\\','/')"
svid_file_name = "server.crt"
svid_key_file_name = "server.key"
svid_bundle_file_name = "bundle.crt"
add_intermediates_to_bundle = false
daemon_mode = true
"@ | Set-Content "$root\conf\helper.conf" -Encoding ascii
    Protect-Dir $root
    $act = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"`"$root\bin\spiffe-helper.exe`" -config `"$root\conf\helper.conf`" >> $logs\helper.log 2>&1`""
    $trg = New-ScheduledTaskTrigger -AtStartup
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName spiffe-helper -Action $act -Trigger $trg -Settings $set -User SYSTEM -RunLevel Highest -Force | Out-Null
    Start-ScheduledTask spiffe-helper
    Start-Sleep 8
    "helper task: $((Get-ScheduledTask spiffe-helper).State)"
    Get-Content "$logs\helper.log" -Tail 6 -ErrorAction SilentlyContinue
    Get-ChildItem $SvidDir | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
}
