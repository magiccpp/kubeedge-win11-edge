# Last log lines, container state and OCI spec devices of a pod on this node (by pod name fragment).
param([string]$Pod = 'camgrab-usb', [int]$Tail = 25)
$env:CONTAINERD_NAMESPACE = 'k8s.io'; $crictl = 'C:\Program Files\containerd\crictl.exe'
Get-ChildItem "C:\var\log\pods\default_$Pod-*\*\*.log" | Sort-Object LastWriteTime | Select-Object -Last 2 | ForEach-Object {
  "--- $($_.FullName) ($($_.Length) bytes)"
  Get-Content $_.FullName -Tail $Tail | ForEach-Object { ($_ -replace '^\S+ \S+ \S+ ', '') } }
"--- containers"; & $crictl ps -a | Select-String 'camgrab|CONTAINER'
$c = & $crictl ps -a -q | ForEach-Object { $j = & $crictl inspect $_ | ConvertFrom-Json; if ($j.status.labels.'io.kubernetes.pod.name' -like "*$Pod*") { $j } } | Select-Object -First 1
if ($c) {
  "state: $($c.status.state) exit=$($c.status.exitCode) reason=$($c.status.reason) msg=$($c.status.message)"
  "spec devices: " + ($c.info.runtimeSpec.windows.devices | ConvertTo-Json -Compress)
  $p = ($c.info.runtimeSpec.process | ConvertTo-Json -Compress -Depth 4); "spec process: " + $p.Substring(0, [Math]::Min(500, $p.Length))
}
