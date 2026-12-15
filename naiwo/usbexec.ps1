# Runs a probe from C:\app inside the running camgrab-usb container.
# usage: usbexec.ps1 [-Probe usb_probe.py|winusb_open.py] [-ProbeArgs "-v"] [-Filter regex]
param([string]$Probe = 'usb_probe.py', [string]$ProbeArgs = '', [string]$Filter = '.')
$crictl = (Get-Command crictl.exe -ErrorAction SilentlyContinue).Source
if (-not $crictl) { $crictl = 'C:\Program Files\containerd\crictl.exe' }
$id = (& $crictl ps --name camgrab -q 2>$null | ForEach-Object {
    $j = & $crictl inspect $_ | ConvertFrom-Json
    if ($j.status.labels.'io.kubernetes.pod.name' -like 'camgrab-usb*') { $_ } } | Select-Object -First 1)
if (-not $id) { "camgrab-usb not running"; exit 1 }
$a = @('exec', $id, 'C:\py\python.exe', "C:\app\$Probe")
if ($ProbeArgs) { $a += $ProbeArgs.Split(' ') }
& $crictl @a 2>&1 | Where-Object { "$_" -match $Filter }
