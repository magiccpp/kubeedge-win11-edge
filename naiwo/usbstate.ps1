# What the running camgrab-usb container really got: devices in the CRI spec, last device-shim
# activity, last plugin allocation, and CPU/memory of the grabber process.
$env:CONTAINERD_NAMESPACE = 'k8s.io'
$crictl = (Get-Command crictl.exe -ErrorAction SilentlyContinue).Source
if (-not $crictl) { $crictl = 'C:\Program Files\containerd\crictl.exe' }
$id = (& $crictl ps --name camgrab -q 2>$null | ForEach-Object {
    $j = & $crictl inspect $_ | ConvertFrom-Json
    if ($j.status.labels.'io.kubernetes.pod.name' -like 'camgrab-usb*') { $_ } } | Select-Object -First 1)
if ($id) {
    $j = & $crictl inspect $id | ConvertFrom-Json
    "container : $($id.Substring(0,12)) created $($j.status.createdAt)"
    "runtime   : $($j.info.runtimeType) handler='$($j.info.sandboxID | ForEach-Object { (& $crictl inspectp $_ | ConvertFrom-Json).info.runtimeHandler })'"
    "devices   : $(($j.info.runtimeSpec.windows.devices | ForEach-Object { $_.id }) -join ', ')"
} else { "container : camgrab-usb not running" }
$logdir = 'C:\var\log'
"shim last : $(Get-Content (Join-Path $logdir ('containerd\device-shim' + '.log')) -Tail 1)"
"plugin    : $(Get-Content (Join-Path $logdir ('kubeedge\device-plugin' + '.log')) -Tail 1)"
Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object { $_.CommandLine -match 'arv_infer' } | ForEach-Object {
    $p = Get-Process -Id $_.ProcessId
    "python    : pid $($p.Id) session $($p.SessionId) cpu-seconds $([int]$p.CPU) rss $([int]($p.WorkingSet64/1MB)) MB handles $($p.HandleCount) threads $($p.Threads.Count)"
}
