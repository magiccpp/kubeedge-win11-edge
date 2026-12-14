# Shows the Windows devices in the OCI spec of a running container (by name fragment) and CRI config devices.
param([string]$Name = 'camgrab-usb')
$env:CONTAINERD_NAMESPACE='k8s.io'; $crictl='C:\Program Files\containerd\crictl.exe'
$id = (& $crictl ps --name camgrab -q --label "io.kubernetes.pod.name" 2>$null)
$ids = & $crictl ps -q
foreach ($i in $ids) { $j = & $crictl inspect $i | ConvertFrom-Json
  if ($j.status.labels.'io.kubernetes.pod.name' -like "*$Name*") {
    "container $($i.Substring(0,12)) pod $($j.status.labels.'io.kubernetes.pod.name')"
    "config.devices: " + ($j.info.config.devices | ConvertTo-Json -Compress)
    "runtimeSpec.windows.devices: " + ($j.info.runtimeSpec.windows.devices | ConvertTo-Json -Compress)
  } }
