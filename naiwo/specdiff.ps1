# Prints the top-level structure of the OCI runtime spec of two containers (pod name fragments), to compare them.
param([string]$A = 'camgrab-usb', [string]$B = 'camgrab-naiwo')
$env:CONTAINERD_NAMESPACE = 'k8s.io'; $crictl = 'C:\Program Files\containerd\crictl.exe'
$all = & $crictl ps -a -q | ForEach-Object { & $crictl inspect $_ | ConvertFrom-Json }
foreach ($n in $A, $B) {
  $c = $all | Where-Object { $_.status.labels.'io.kubernetes.pod.name' -like "*$n*" } | Select-Object -First 1
  "=== $n"
  if (-not $c) { '  not found'; continue }
  $s = $c.info.runtimeSpec
  "  keys: " + (($s | Get-Member -MemberType NoteProperty).Name -join ', ')
  "  process.user: " + ($s.process.user | ConvertTo-Json -Compress)
  "  root: " + ($s.root | ConvertTo-Json -Compress)
  $w = $s.windows | Select-Object * -ExcludeProperty layerFolders
  "  windows (without layerFolders): " + ($w | ConvertTo-Json -Compress -Depth 6)
  "  layerFolders: " + @($s.windows.layerFolders).Count
  if ($s.linux) { "  linux: " + ($s.linux | ConvertTo-Json -Compress -Depth 4) }
  "  runtime: " + ($c.info.runtimeType) + " / " + ($c.info.runtimeOptions | ConvertTo-Json -Compress)
}
