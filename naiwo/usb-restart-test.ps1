# Runs cam/usb/restart_test.py (from C:\ke\usbtest) in a throw-away container.
# Scale camgrab-usb to 0 first: only one process can have the camera.
# usage: usb-restart-test.ps1 [-Variant patched|stock] [-Rounds 5] [-Scenarios "kill hung"] [-UsbMode sync]
param([string]$Variant = 'patched', [string]$Rounds = "5", [string]$Scenarios = 'close exit _exit kill hung hung-idle', [string]$UsbMode = '')
$env:CONTAINERD_NAMESPACE = 'k8s.io'; $ctr = 'C:\Program Files\containerd\ctr.exe'
$usbClass = 'class://A5DCBF10-6530-11D2-901F-00C04FB951ED'; $hubClass = 'class://F18A0E88-C30C-11D0-8815-00A0C906BED8'
$img = '192.168.4.51:5005/camgrab:v4'; $dev = @('--device', $usbClass)
if ($Variant -eq 'stock') { $img += '-stocklibusb'; $dev += @('--device', $hubClass) }
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes('C:\ke\usbtest\restart_test.py'))
$sc = $Scenarios.Trim() -replace '\s+', ','
$py = "import base64,subprocess,sys;open(r'C:\t.py','wb').write(base64.b64decode('$b64'));subprocess.call([sys.executable,'-u',r'C:\t.py','$Rounds','$sc'])"
$a = @('run', '--rm') + $dev
if ($UsbMode) { $a += @('--env', "CAM_USB_MODE=$UsbMode") }
$a += @($img, 'usbrestart', 'C:\py\python.exe', '-u', '-c', $py)
"=== $Variant libusb, usb mode '$UsbMode'"
& $ctr @a 2>$null
& $ctr containers rm usbrestart 2>$null | Out-Null
