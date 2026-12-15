# Runs a probe script in throw-away process-isolated containers with different sets of device
# interface classes, to see what libusb (usb_probe.py) or plain WinUSB (winusb_open.py) needs.
# Probe scripts must be in C:\ke\usbtest (scp). Stop any pod that holds the camera first.
param([string]$Image = '192.168.4.51:5005/camgrab:v2', [string]$Probe = 'usb_probe.py', [string]$Filter = '2676|sees|opened|OPEN|error|interface')
$env:CONTAINERD_NAMESPACE = 'k8s.io'; $ctr = 'C:\Program Files\containerd\ctr.exe'
$HUB = 'F18A0E88-C30C-11D0-8815-00A0C906BED8'; $DEV = 'A5DCBF10-6530-11D2-901F-00C04FB951ED'
$HCD = '3ABF6F2D-71C4-462A-8A92-1E6861E6AF27'; $WU = '8E1A0D3C-5B7F-4C62-9A41-3D2F6B7C9E10'
$sets = [ordered]@{
  'no device class'                       = @()
  'winusb GUID only'                      = @($WU)
  'USB device only'                       = @($DEV)
  'hub only'                              = @($HUB)
  'hub + winusb GUID'                     = @($HUB,$WU)
  'device + hub'                          = @($DEV,$HUB)
  'device + hub + winusb GUID'            = @($DEV,$HUB,$WU)
  'device + hub + host controller'        = @($DEV,$HUB,$HCD)
  'device + hub + host ctrl + winusb GUID' = @($DEV,$HUB,$HCD,$WU)
}
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes("C:\ke\usbtest\$Probe"))
$i = 0
foreach ($k in $sets.Keys) {
  $i++; $id = "usbtest$i"
  "=== $k"
  $a = @('run','--rm')
  foreach ($g in $sets[$k]) { $a += @('--device', "class://$g") }
  $a += @($Image, $id, 'C:\py\python.exe', '-c', "import base64;exec(base64.b64decode('$b64'))")
  & $ctr @a 2>&1 | Where-Object { "$_" -match $Filter } | ForEach-Object { "  $_" }
  & $ctr containers rm $id 2>$null | Out-Null
}
