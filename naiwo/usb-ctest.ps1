# Runs cam/usb/usb_probe.py in throw-away process-isolated containers with different sets of device
# interface classes, to see what libusb needs. Probe script must be in C:\ke\usbtest (scp).
param([string]$Image = '192.168.4.51:5005/camgrab:v1', [string]$Extra = '')
$env:CONTAINERD_NAMESPACE = 'k8s.io'; $ctr = 'C:\Program Files\containerd\ctr.exe'
$HUB = 'F18A0E88-C30C-11D0-8815-00A0C906BED8'; $DEV = 'A5DCBF10-6530-11D2-901F-00C04FB951ED'; $HCD = '3ABF6F2D-71C4-462A-8A92-1E6861E6AF27'
$sets = [ordered]@{ 'no device class' = @(); 'USB device only' = @($DEV); 'hub only' = @($HUB); 'device + hub' = @($DEV,$HUB); 'device + hub + host controller' = @($DEV,$HUB,$HCD) }
if ($Extra) { $sets["device + hub + host controller + $Extra"] = @($DEV,$HUB,$HCD) + $Extra.Split(',') }
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes('C:\ke\usbtest\usb_probe.py'))
$i = 0
foreach ($k in $sets.Keys) {
  $i++; $id = "usbtest$i"
  "=== $k"
  $a = @('run','--rm')
  foreach ($g in $sets[$k]) { $a += @('--device', "class://$g") }
  $a += @($Image, $id, 'C:\py\python.exe', '-c', "import base64;exec(base64.b64decode('$b64'))")
  & $ctr @a 2>&1 | ForEach-Object { "  $_" }
  "  exit=$LASTEXITCODE"
  & $ctr containers rm $id 2>$null | Out-Null
}
