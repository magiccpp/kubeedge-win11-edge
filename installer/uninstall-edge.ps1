<#
.SYNOPSIS
  Removes what install-edge.ps1 installed: EdgeCore, the device plugin task,
  all pods/containers/images, containerd, nerdctl, crictl, CNI config and the
  HNS nat network.

.DESCRIPTION
  By default the downloaded artifacts (payloadDir) and the Windows "Containers"
  feature are kept, so a reinstall is quick. The Node object in the cluster is
  not touched: remove it on the cloud side with  kubectl delete node <name>.

.PARAMETER RemovePayload   also delete config.payloadDir
.PARAMETER RemoveFeature   also disable the Containers feature (needs a reboot)
.PARAMETER KeepImages      keep C:\ProgramData\containerd (images and snapshots)

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\uninstall-edge.ps1 -ConfigPath .\edge-config.json
#>
#requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'edge-config.json'),
    [switch]$RemovePayload,
    [switch]$RemoveFeature,
    [switch]$KeepImages
)
$ErrorActionPreference = 'Continue'
function Step($m) { Write-Host "== $m" -ForegroundColor Cyan }
$cfg = $null
if (Test-Path $ConfigPath) { $cfg = Get-Content $ConfigPath -Raw | ConvertFrom-Json }
$cd = 'C:\Program Files\containerd'
$env:CRI_CONFIG_FILE = "$cd\crictl.yaml"

function Remove-Tree([string]$Path) {
    if (-not (Test-Path $Path)) { return }
    Remove-Item $Path -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path $Path) {
        # container layers carry restrictive ACLs and reparse points
        cmd /c "takeown /f `"$Path`" /r /d y >nul 2>&1"
        cmd /c "icacls `"$Path`" /grant *S-1-5-32-544:F /t /c /q >nul 2>&1"
        cmd /c "rd /s /q `"$Path`" 2>nul"
    }
    if (Test-Path $Path) { Write-Warning "could not remove $Path completely (reboot and delete it)" } else { "removed $Path" }
}

Step 'device plugin task'
if (Get-ScheduledTask -TaskName 'win-accel-device-plugin' -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName 'win-accel-device-plugin' -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName 'win-accel-device-plugin' -Confirm:$false
    'task removed'
}
Get-Process win-accel-device-plugin -ErrorAction SilentlyContinue | Stop-Process -Force

Step 'EdgeCore'
if (Get-Service edgecore -ErrorAction SilentlyContinue) {
    Stop-Service edgecore -Force -ErrorAction SilentlyContinue
    sc.exe delete edgecore | Out-Null
    'service removed'
}
Get-Process edgecore -ErrorAction SilentlyContinue | Stop-Process -Force

Step 'TPM node identity (Ghostunnel, SPIRE agent)'
$gt = 'C:\Program Files\spire\bin\ghostunnel.exe'
foreach ($p in 10000, 10002, 10004) {
    if (Get-Service "ghostunnel-$p" -ErrorAction SilentlyContinue) {
        # no restart by the service manager, no waiting for open connections
        sc.exe failureflag "ghostunnel-$p" 0 | Out-Null
        sc.exe failure "ghostunnel-$p" reset= 0 actions= '""' | Out-Null
        $id = (Get-CimInstance Win32_Service -Filter "Name='ghostunnel-$p'").ProcessId
        if ($id) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue; Start-Sleep 1 }
        & $gt service uninstall --service-name "ghostunnel-$p" | Out-Null
        "ghostunnel-$p removed"
    }
}
if (Get-Service spire-agent -ErrorAction SilentlyContinue) {
    Stop-Service spire-agent -Force -ErrorAction SilentlyContinue
    sc.exe delete spire-agent | Out-Null
    Start-Sleep 2
    'service removed (the DevID key stays in the staging directory; it is only usable in this TPM)'
}
Remove-Tree 'C:\Program Files\spire'
Remove-Tree 'C:\var\log\spire'

Step 'pods, containers, images'
if ((Get-Service containerd -ErrorAction SilentlyContinue) -and (Get-Service containerd).Status -eq 'Running' -and (Test-Path "$cd\crictl.exe")) {
    $pods = @(cmd /c "`"$cd\crictl.exe`" pods -q 2>nul")
    foreach ($p in $pods) { if ($p) { cmd /c "`"$cd\crictl.exe`" stopp $p >nul 2>&1"; cmd /c "`"$cd\crictl.exe`" rmp -f $p >nul 2>&1" } }
    "removed $($pods.Count) pod sandbox(es)"
    if (-not $KeepImages) {
        # let containerd delete its own snapshots; far more reliable than deleting layer folders
        cmd /c "`"$cd\crictl.exe`" rmi --all >nul 2>&1"
        foreach ($ns in @(cmd /c "`"$cd\ctr.exe`" namespaces ls -q 2>nul")) {
            if (-not $ns) { continue }
            foreach ($c in @(cmd /c "`"$cd\ctr.exe`" -n $ns containers ls -q 2>nul")) { if ($c) { cmd /c "`"$cd\ctr.exe`" -n $ns tasks kill -s SIGKILL $c >nul 2>&1"; cmd /c "`"$cd\ctr.exe`" -n $ns containers rm $c >nul 2>&1" } }
            foreach ($i in @(cmd /c "`"$cd\ctr.exe`" -n $ns images ls -q 2>nul")) { if ($i) { cmd /c "`"$cd\ctr.exe`" -n $ns images rm $i >nul 2>&1" } }
        }
        Start-Sleep 5   # garbage collection of snapshots
        'images removed'
    }
}

Step 'containerd'
if (Get-Service containerd -ErrorAction SilentlyContinue) {
    Stop-Service containerd -Force -ErrorAction SilentlyContinue
    if (Test-Path "$cd\containerd.exe") { cmd /c "`"$cd\containerd.exe`" --unregister-service >nul 2>&1" }
    if (Get-Service containerd -ErrorAction SilentlyContinue) { sc.exe delete containerd | Out-Null }
    'service removed'
}
Get-Process containerd, containerd-shim-runhcs-v1 -ErrorAction SilentlyContinue | Stop-Process -Force

Step 'HNS nat network'
try {
    Get-HnsNetwork | Where-Object { $_.Name -eq 'nat' } | ForEach-Object { Remove-HnsNetwork $_; "removed HNS network $($_.Name) $($_.Subnets.AddressPrefix)" }
} catch { Write-Warning "HNS cleanup: $($_.Exception.Message)" }

Step 'files'
Remove-Tree 'C:\etc\kubeedge'
Remove-Tree 'C:\var\lib\kubeedge'
Remove-Tree 'C:\var\lib\kubelet'
Remove-Tree 'C:\var\lib\edged'
Remove-Tree 'C:\var\log\kubeedge'
Remove-Tree 'C:\var\log\containerd'
Remove-Tree 'C:\var\log\pods'
Remove-Tree 'C:\var\log\containers'
Remove-Item 'C:\usr\local\bin\edgecore.exe' -Force -ErrorAction SilentlyContinue
Remove-Tree $cd
if (-not $KeepImages) { Remove-Tree 'C:\ProgramData\containerd' }
foreach ($d in 'C:\usr\local\bin', 'C:\usr\local', 'C:\usr', 'C:\var\lib', 'C:\var\log', 'C:\var', 'C:\etc') {
    if ((Test-Path $d) -and -not (Get-ChildItem $d -Force)) { Remove-Item $d -Force }
}
if ($RemovePayload -and $cfg -and $cfg.payloadDir) { Remove-Tree $cfg.payloadDir }

Step 'environment'
$mp = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$new = ($mp.Split(';') | Where-Object { $_ -and $_ -ne $cd }) -join ';'
if ($new -ne $mp) { [Environment]::SetEnvironmentVariable('Path', $new, 'Machine'); 'PATH entry removed' }
foreach ($e in 'CRI_CONFIG_FILE', 'CNI_PATH', 'NETCONFPATH', 'CONTAINERD_NAMESPACE') { [Environment]::SetEnvironmentVariable($e, $null, 'Machine') }

if ($RemoveFeature) {
    Step 'Windows feature: Containers'
    Disable-WindowsOptionalFeature -Online -FeatureName Containers -NoRestart | Out-Null
    'disabled (reboot to finish)'
}

Step 'left on the machine'
foreach ($p in 'C:\etc\kubeedge', $cd, 'C:\ProgramData\containerd', 'C:\var\lib\kubelet') { '{0,-32} {1}' -f $p, $(if (Test-Path $p) { 'still present' } else { 'gone' }) }
Get-Service containerd, edgecore -ErrorAction SilentlyContinue | Format-Table Name, Status | Out-String
if ($cfg) { "cluster: remove the node object with  kubectl delete node $($cfg.node.name)" }
