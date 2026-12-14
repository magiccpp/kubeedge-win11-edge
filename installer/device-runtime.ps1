<#
.SYNOPSIS
  Adds a containerd runtime handler that lets a device plugin give a process-isolated Windows
  container several device interface classes (needed for USB cameras through libusb / Aravis).

.DESCRIPTION
  Kubernetes delivers only ONE device class per Windows container: the kubelet merges a
  container's device specs by ContainerPath and containerd's Windows CRI demands an empty
  ContainerPath. libusb needs three classes (USB device, hub, host controller).

  The handler runs containerd-shim-devices.exe (device-shim/), a wrapper around the normal
  runhcs shim. It reads ACCEL_<KIND>_DEVICE_CLASSES from the container's environment (set by
  win-accel-device-plugin) and adds those classes to the container's OCI spec. Containers without
  such a variable are not changed.

  Two ways to select it are configured:
    - handler "runhcs-wcow-process-devices", for a RuntimeClass (plain Kubernetes)
    - containerd's "untrusted workload" handler, selected by the pod annotation
      io.kubernetes.cri.untrusted-workload: "true". KubeEdge needs this one: EdgeCore does not
      sync RuntimeClass objects to the edge. The name is historical; isolation is the same
      process isolation as the default handler.

  Idempotent. Restarts containerd and edgecore (running containers keep running).
  -Remove takes it out again.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\device-runtime.ps1 -ShimSource C:\ke\containerd-shim-devices.exe
#>
#requires -RunAsAdministrator
param(
    [string]$ShimSource = 'C:\ke\containerd-shim-devices.exe',
    [string]$Handler = 'runhcs-wcow-process-devices',
    [switch]$Remove
)
$ErrorActionPreference = 'Stop'
$cd = 'C:\Program Files\containerd'; $cfg = "$cd\config.toml"; $shim = "$cd\containerd-shim-devices.exe"
$utf8 = New-Object Text.UTF8Encoding $false
$begin = "# >>> $Handler (device-runtime.ps1)"; $end = "# <<< $Handler"

if (-not $Remove) {
    if (-not (Test-Path $ShimSource)) { throw "$ShimSource not found (build it with device-shim/build.sh)" }
    if (-not (Test-Path "$cd\containerd-shim-runhcs-v1.exe")) { throw "the real shim is not in $cd" }
    Copy-Item $ShimSource $shim -Force
}

$text = [IO.File]::ReadAllText($cfg)
$text = [regex]::Replace($text, "(?s)\r?\n?" + [regex]::Escape($begin) + ".*?" + [regex]::Escape($end) + "\r?\n?", "`n")

$untrusted = '(?s)(\[plugins\."io\.containerd\.grpc\.v1\.cri"\.containerd\.untrusted_workload_runtime\].*?)(?=\r?\n\s*\[)'
if (-not $Remove) {
    $block = @"
$begin
        [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.$Handler]
          container_annotations = ["io.microsoft.container.*"]
          runtime_type = "io.containerd.runhcs.v1"
          runtime_path = '$shim'
          [plugins."io.containerd.grpc.v1.cri".containerd.runtimes.$Handler.options]
            ScrubLogs = true
$end
"@
    $m = [regex]::Match($text, '(?m)^\s*\[plugins\."io\.containerd\.grpc\.v1\.cri"\.containerd\.untrusted_workload_runtime\]')
    if (-not $m.Success) { throw 'config.toml: untrusted_workload_runtime table not found' }
    $text = $text.Insert($m.Index, $block + "`n")
}
# untrusted_workload_runtime: set (or clear) runtime_type and runtime_path inside its own table
$u = [regex]::Match($text, $untrusted)
if (-not $u.Success) { throw 'config.toml: untrusted_workload_runtime table not found' }
$type = if ($Remove) { '""' } else { '"io.containerd.runhcs.v1"' }
$path = if ($Remove) { '""' } else { "'$shim'" }
$sec = [regex]::Replace($u.Value, '(?m)^(\s*runtime_type = ).*$', { param($x) $x.Groups[1].Value + $type })
$sec = [regex]::Replace($sec, '(?m)^(\s*runtime_path = ).*$', { param($x) $x.Groups[1].Value + $path })
$sec = [regex]::Replace($sec, '(?m)^(\s*base_runtime_spec = ).*$', { param($x) $x.Groups[1].Value + '""' })
$text = $text.Remove($u.Index, $u.Length).Insert($u.Index, $sec)

Copy-Item $cfg "$cfg.bak-devices" -Force
[IO.File]::WriteAllText($cfg, $text, $utf8)
# containerd refuses to start on a broken config: check before restarting
& "$cd\containerd.exe" --config $cfg config dump | Out-Null
if ($LASTEXITCODE -ne 0) { Copy-Item "$cfg.bak-devices" $cfg -Force; throw 'new config.toml does not parse; restored the old one' }

Restart-Service containerd -Force      # stops edgecore too (it depends on containerd)
Start-Sleep 3
Start-Service edgecore
Start-Sleep 5
if ($Remove -and (Test-Path $shim)) { Remove-Item $shim -Force }
Get-Service containerd, edgecore | ForEach-Object { "{0,-11} {1}" -f $_.Name, $_.Status }
"handler $Handler " + $(if ($Remove) { 'removed' } else { "added (shim $shim)" })
Select-String -Path $cfg -Pattern 'runtime_path = .+devices|untrusted_workload_runtime\]' | ForEach-Object { "{0,4}: {1}" -f $_.LineNumber, $_.Line.Trim() }
