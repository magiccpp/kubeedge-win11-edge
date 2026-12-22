<#
.SYNOPSIS
  Installs a KubeEdge Windows edge node: containerd (process isolation), nerdctl,
  crictl, the Windows nat CNI plugin and EdgeCore (via keadm join).

.DESCRIPTION
  Everything site-specific comes from a JSON config file (cloud server, node name,
  token, registry, versions ...). See edge-config.json.

  Artifacts are taken from config.payloadDir when present (offline install);
  otherwise they are downloaded from the projects' GitHub releases when
  config.allowDownload is true.

  The script is idempotent: steps that are already done are skipped.
  Exit codes: 0 = installed, 3010 = Windows features enabled, reboot and run again.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install-edge.ps1 -ConfigPath .\edge-config.json
#>
#requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'edge-config.json'),
    [switch]$Restart          # reboot automatically when the Containers feature needs it
)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object Text.UTF8Encoding $false
function Step($m) { Write-Host "== $m" -ForegroundColor Cyan }
function Native {
    # run a native program, return its output lines, throw on a non-zero exit code
    param([string]$Exe, [string[]]$Arguments, [switch]$IgnoreExit)
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $out = & $Exe @Arguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE; $ErrorActionPreference = $old
    if ($code -ne 0 -and -not $IgnoreExit) { throw "$Exe exited with $code`n$($out -join "`n")" }
    $out
}

# ---------------------------------------------------------------- config
if (-not (Test-Path $ConfigPath)) { throw "config file not found: $ConfigPath" }
$cfg = Get-Content $ConfigPath -Raw | ConvertFrom-Json
foreach ($k in 'cloud', 'node', 'versions') { if (-not $cfg.$k) { throw "config: section '$k' is missing" } }
if (-not $cfg.cloud.server) { throw 'config: cloud.server is required' }
if (-not $cfg.node.name)    { throw 'config: node.name is required' }
$token = $cfg.cloud.token
if (-not $token -and $cfg.cloud.tokenFile -and (Test-Path $cfg.cloud.tokenFile)) { $token = (Get-Content $cfg.cloud.tokenFile -Raw).Trim() }
$wsPort   = if ($cfg.cloud.websocketPort) { $cfg.cloud.websocketPort } else { 10000 }
$payload  = if ($cfg.payloadDir) { $cfg.payloadDir } else { Join-Path $env:TEMP 'kubeedge-payload' }
$v        = $cfg.versions
$cd       = 'C:\Program Files\containerd'
$sandbox  = if ($cfg.registry.sandboxImage) { $cfg.registry.sandboxImage } else { 'registry.k8s.io/pause:3.10' }
# Keep the pod subnet outside 172.16.0.0/12: the Hyper-V "Default Switch" takes a random /20 from
# that range at every boot, and when it lands inside the pod subnet HNS cannot create the nat
# network (hcnCreateNetwork ... duplicate name) and no pod starts.
$subnet   = if ($cfg.cni.subnet)  { $cfg.cni.subnet }  else { '10.244.0.0/16' }
$gateway  = if ($cfg.cni.gateway) { $cfg.cni.gateway } else { '10.244.0.1' }
New-Item -ItemType Directory -Force $payload | Out-Null

$build = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuild
Step "host: $((Get-CimInstance Win32_OperatingSystem).Caption) build $build, node '$($cfg.node.name)' -> cloud $($cfg.cloud.server):$wsPort"
if ($build -lt 20348) {
    Write-Warning "build $build is older than Windows Server 2022 / Windows 11: process isolation only works with a container image of exactly this build."
}

# ---------------------------------------------------------------- Windows feature
Step 'Windows feature: Containers'
$feat = Get-WindowsOptionalFeature -Online -FeatureName Containers
if ($feat.State -ne 'Enabled') {
    $r = Enable-WindowsOptionalFeature -Online -FeatureName Containers -All -NoRestart
    if ($r.RestartNeeded) {
        if ($Restart) { Write-Host 'rebooting; run the script again afterwards'; Restart-Computer -Force }
        Write-Warning 'Containers feature enabled. Reboot, then run this script again.'
        exit 3010
    }
} else { 'already enabled' }

# ---------------------------------------------------------------- artifacts
function Get-Artifact {
    param([string]$File, [string]$Url)
    $path = Join-Path $payload $File
    if (Test-Path $path) { return $path }
    if (-not $cfg.allowDownload) { throw "$File is not in $payload and allowDownload is false" }
    Write-Host "downloading $Url"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $Url -OutFile "$path.part" -UseBasicParsing
    Move-Item "$path.part" $path -Force
    $path
}
Step 'artifacts'
$ke = $v.kubeedge
$art = @{
    containerd = Get-Artifact "containerd-$($v.containerd)-windows-amd64.tar.gz" "https://github.com/containerd/containerd/releases/download/v$($v.containerd)/containerd-$($v.containerd)-windows-amd64.tar.gz"
    nerdctl    = Get-Artifact "nerdctl-$($v.nerdctl)-windows-amd64.tar.gz" "https://github.com/containerd/nerdctl/releases/download/v$($v.nerdctl)/nerdctl-$($v.nerdctl)-windows-amd64.tar.gz"
    crictl     = Get-Artifact "crictl-$($v.crictl)-windows-amd64.tar.gz" "https://github.com/kubernetes-sigs/cri-tools/releases/download/$($v.crictl)/crictl-$($v.crictl)-windows-amd64.tar.gz"
    cni        = Get-Artifact "windows-container-networking-cni-amd64-$($v.cni).zip" "https://github.com/microsoft/windows-container-networking/releases/download/$($v.cni)/windows-container-networking-cni-amd64-$($v.cni).zip"
    keadm      = Get-Artifact "keadm-$ke-windows-amd64.tar.gz" "https://github.com/kubeedge/kubeedge/releases/download/$ke/keadm-$ke-windows-amd64.tar.gz"
    kubeedge   = Get-Artifact "kubeedge-$ke-windows-amd64.tar.gz" "https://github.com/kubeedge/kubeedge/releases/download/$ke/kubeedge-$ke-windows-amd64.tar.gz"
    checksum   = Get-Artifact "checksum_kubeedge-$ke-windows-amd64.tar.gz.txt" "https://github.com/kubeedge/kubeedge/releases/download/$ke/checksum_kubeedge-$ke-windows-amd64.tar.gz.txt"
}
$art.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0,-11} {1}' -f $_.Name, (Split-Path $_.Value -Leaf) }

# ---------------------------------------------------------------- containerd
Step "containerd $($v.containerd)"
if (-not (Get-Service containerd -ErrorAction SilentlyContinue)) {
    New-Item -ItemType Directory -Force $cd, "$cd\cni\bin", "$cd\cni\conf", "$cd\certs.d", C:\var\log\containerd | Out-Null
    Native tar @('-xzf', $art.containerd, '-C', $cd, '--strip-components=1') | Out-Null
    Native tar @('-xzf', $art.crictl, '-C', $cd) | Out-Null
    Native tar @('-xzf', $art.nerdctl, '-C', $cd) | Out-Null
    Expand-Archive $art.cni "$cd\cni\bin" -Force

    # config: process isolation is the default runtime (runhcs-wcow-process)
    $c = (Native "$cd\containerd.exe" @('config', 'default')) -join "`n"
    $c = $c -replace 'sandbox_image = "[^"]*"', "sandbox_image = `"$sandbox`""
    $c = [regex]::Replace($c, '(\[plugins\."io\.containerd\.grpc\.v1\.cri"\.registry\]\s*\n\s*)config_path = ""', '$1config_path = "C:\\Program Files\\containerd\\certs.d"')
    [IO.File]::WriteAllText("$cd\config.toml", $c, $utf8)

    # plain-http registries. Windows cannot have ':' in a directory name: host_port_
    foreach ($reg in @($cfg.registry.insecure)) {
        if (-not $reg) { continue }
        $d = "$cd\certs.d\$($reg -replace ':', '_')_"
        New-Item -ItemType Directory -Force $d | Out-Null
        [IO.File]::WriteAllText("$d\hosts.toml", "server = `"http://$reg`"`n`n[host.`"http://$reg`"]`n  capabilities = [`"pull`", `"resolve`"]`n", $utf8)
    }
    # pod network: Windows NAT network created on demand by the nat CNI plugin
    $nat = [ordered]@{ cniVersion = '0.2.0'; name = 'nat'; type = 'nat'; master = 'Ethernet'
        ipam = [ordered]@{ subnet = $subnet; routes = @(@{ GW = $gateway }) }
        capabilities = [ordered]@{ portMappings = $true; dns = $true } }
    [IO.File]::WriteAllText("$cd\cni\conf\0-containerd-nat.conf", ($nat | ConvertTo-Json -Depth 5 -Compress), $utf8)
    [IO.File]::WriteAllText("$cd\crictl.yaml", "runtime-endpoint: npipe://./pipe/containerd-containerd`nimage-endpoint: npipe://./pipe/containerd-containerd`ntimeout: 30`n", $utf8)

    $mp = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($mp -notlike "*$cd*") { [Environment]::SetEnvironmentVariable('Path', "$mp;$cd", 'Machine') }
    [Environment]::SetEnvironmentVariable('CRI_CONFIG_FILE', "$cd\crictl.yaml", 'Machine')
    [Environment]::SetEnvironmentVariable('CNI_PATH', "$cd\cni\bin", 'Machine')          # nerdctl
    [Environment]::SetEnvironmentVariable('NETCONFPATH', "$cd\cni\conf", 'Machine')      # nerdctl
    [Environment]::SetEnvironmentVariable('CONTAINERD_NAMESPACE', 'k8s.io', 'Machine')   # nerdctl/ctr see the kubelet's containers

    Native "$cd\containerd.exe" @('--register-service', '--config', "$cd\config.toml", '--log-file', 'C:\var\log\containerd\containerd.log') | Out-Null
    Start-Service containerd
    Start-Sleep 3
} else { 'service already present, skipped' }
if ((Get-Service containerd).Status -ne 'Running') { Start-Service containerd; Start-Sleep 3 }
(Native "$cd\ctr.exe" @('version')) | Select-String 'Version' | ForEach-Object { $_.Line.Trim() } | Select-Object -Unique
(Native "$cd\nerdctl.exe" @('--version'))
Select-String -Path "$cd\config.toml" -Pattern 'sandbox_image|default_runtime_name' | ForEach-Object { $_.Line.Trim() }

# ---------------------------------------------------------------- TPM node identity (SPIRE + Ghostunnel), optional
# Before EdgeCore: the join itself (CA, token, node certificate) already goes through the tunnel, so a
# join token is of no use to a machine whose TPM is not registered.
$joinAddr = $cfg.cloud.server
if ($cfg.spire.enabled) {
    Step 'TPM node identity: SPIRE agent and Ghostunnel'
    $src = if ($cfg.spire.source) { $cfg.spire.source } else { Join-Path $payload 'spire' }
    if (-not (Test-Path "$src\devid\devid.crt.pem")) { throw "no DevID certificate in $src\devid: provision this machine first (README, 'TPM node identity'), then run this script again" }
    $gw = if ($cfg.spire.serverAddress) { $cfg.spire.serverAddress } else { $cfg.cloud.server }
    $sp = @{ ServerAddress = $gw; Source = $src }
    if ($cfg.spire.serverPort)  { $sp.ServerPort = $cfg.spire.serverPort }
    if ($cfg.spire.trustDomain) { $sp.TrustDomain = $cfg.spire.trustDomain }
    & (Join-Path $PSScriptRoot 'spire-agent.ps1') @sp | Select-Object -Last 4
    & (Join-Path $PSScriptRoot 'ghostunnel.ps1') -Gateway $gw -Source $src
    if (-not (Get-NetTCPConnection -State Listen -LocalAddress 127.0.0.1 -LocalPort 10002 -ErrorAction SilentlyContinue)) {
        throw "Ghostunnel has no certificate yet: is the node registered (nuc2/spire-node.sh $($cfg.node.name))? See C:\var\log\spire\agent.log"
    }
    $joinAddr = '127.0.0.1'
}

# ---------------------------------------------------------------- EdgeCore
Step "KubeEdge EdgeCore $ke"
if (-not (Get-Service edgecore -ErrorAction SilentlyContinue)) {
    if (-not $token) { throw 'no join token: set cloud.token or cloud.tokenFile (get it with "keadm gettoken" on the cloud side)' }
    $bin = Join-Path $payload 'bin'; New-Item -ItemType Directory -Force $bin | Out-Null
    Native tar @('-xzf', $art.keadm, '-C', $bin, '--strip-components=2', "keadm-$ke-windows-amd64/keadm/keadm.exe") | Out-Null
    Copy-Item "$bin\keadm.exe" "$cd\keadm.exe" -Force
    # keadm refuses to run when its management directory is not empty
    if ((Test-Path C:\etc\kubeedge) -and (Get-ChildItem C:\etc\kubeedge -Force)) { throw 'C:\etc\kubeedge is not empty; run uninstall-edge.ps1 first' }
    $a = @('join', "--cloudcore-ipport=${joinAddr}:$wsPort", "--edgenode-name=$($cfg.node.name)",
           "--kubeedge-version=$ke", "--token=$token", '--remote-runtime-endpoint=npipe://./pipe/containerd-containerd',
           "--tarballpath=$payload")
    if ($cfg.node.labels) { $a += "--labels=$($cfg.node.labels)" }
    $out = Native "$bin\keadm.exe" $a -IgnoreExit
    $out | Select-Object -Last 4
    if (-not (Get-Service edgecore -ErrorAction SilentlyContinue)) {
        if ($out -match 'node already exists') {
            throw "A node named '$($cfg.node.name)' is already registered in the cluster. Remove it on the cloud side (kubectl delete node $($cfg.node.name)) or choose another node.name, then run this script again."
        }
        throw 'keadm join failed (see output above)'
    }

    $p = 'C:\etc\kubeedge\config\edgecore.yaml'
    $y = Get-Content $p -Raw
    $y = $y -replace 'podSandboxImage: \S+', "podSandboxImage: $sandbox"
    if ($cfg.edgecore.enableEdgeStream) { $y = [regex]::Replace($y, '(edgeStream:\s*\r?\n\s*)enable: false', '$1enable: true') }
    # Container start can exceed the 2 min default (LSM hang seen in a Win11 VM: 141 s per start)
    if ($cfg.edgecore.runtimeRequestTimeout) { $y = $y -replace 'runtimeRequestTimeout: \S+', "runtimeRequestTimeout: $($cfg.edgecore.runtimeRequestTimeout)" }
    [IO.File]::WriteAllText($p, $y, $utf8)
    # restart on failure, and after containerd
    Native sc.exe @('failure', 'edgecore', 'reset=', '3600', 'actions=', 'restart/10000/restart/10000/restart/60000') | Out-Null
    Native sc.exe @('config', 'edgecore', 'depend=', 'containerd') | Out-Null
    # not Restart-Service: its start comes before the old process has let go, that start dies and
    # Windows only restarts the service 10 s later
    Stop-Service edgecore -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 60 -and (Get-Process edgecore -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep 3
    Start-Service edgecore
    Start-Sleep 15
} else { 'service already present, skipped' }

# ---------------------------------------------------------------- key material
# keadm leaves the node key and the configuration readable by every local user, and creates its
# directories with the rights of C:\, where every user may change files (CA file, edgecore.exe)
Step 'access rights: C:\etc\kubeedge for SYSTEM and Administrators only, C:\usr\local\bin read-only for users'
Remove-Item C:\etc\kubeedge\bootstrap-edgecore.conf -Force -ErrorAction SilentlyContinue      # join token left by keadm
icacls C:\etc\kubeedge /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' /Q | Out-Null
icacls C:\usr\local\bin /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' 'BUILTIN\Users:(OI)(CI)RX' /Q | Out-Null
foreach ($d in 'C:\etc\kubeedge', 'C:\usr\local\bin') { icacls "$d\*" /reset /T /Q | Out-Null }

# ---------------------------------------------------------------- a node that had already joined directly
if ($cfg.spire.enabled -and -not (Select-String -Path C:\etc\kubeedge\config\edgecore.yaml -Pattern '127\.0\.0\.1:10000\b' -Quiet)) {
    Step 'EdgeCore: connect through the tunnel'
    & (Join-Path $PSScriptRoot 'edgecore-tunnel.ps1') -Enable
}

# ---------------------------------------------------------------- device plugin (GPU / NPU)
if ($cfg.devicePlugin.enabled) {
    Step 'accelerator device plugin'
    $src = Join-Path $payload 'win-accel-device-plugin.exe'
    if (Test-Path $src) {
        Copy-Item $src "$cd\win-accel-device-plugin.exe" -Force
        $taskArgs = "/c `"`"$cd\win-accel-device-plugin.exe`" $($cfg.devicePlugin.args) >> C:\var\log\kubeedge\device-plugin.log 2>&1`""
        $action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument $taskArgs
        $trigger = New-ScheduledTaskTrigger -AtStartup
        $set = New-ScheduledTaskSettingsSet -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask -TaskName 'win-accel-device-plugin' -Action $action -Trigger $trigger -Settings $set -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
        Stop-ScheduledTask -TaskName 'win-accel-device-plugin' -ErrorAction SilentlyContinue
        Get-Process win-accel-device-plugin -ErrorAction SilentlyContinue | Stop-Process -Force
        Start-ScheduledTask -TaskName 'win-accel-device-plugin'
        "scheduled task 'win-accel-device-plugin' started (args: '$($cfg.devicePlugin.args)')"
    } else { Write-Warning "$src not found, device plugin skipped" }
}

# ---------------------------------------------------------------- summary
Step 'result'
Get-Service containerd, edgecore | Format-Table Name, Status, StartType -AutoSize | Out-String
"node name : $($cfg.node.name)"
"cloud     : $($cfg.cloud.server):$wsPort$(if ($cfg.spire.enabled) { ' through Ghostunnel (127.0.0.1)' })"
"logs      : C:\var\log\kubeedge\edgecore.log, C:\var\log\containerd\containerd.log"
"check     : kubectl get node $($cfg.node.name)   (on the cloud side)"
