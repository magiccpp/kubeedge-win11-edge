# Runs cam/usb/usb_enum_stress.py (from C:\ke\usbtest) in a throw-away container that gets only the
# USB device class, like a Kubernetes pod. usage: usb-stress.ps1 [-Image ...] [-N 20000] [-Cycles 2000]
param([string]$Image = '192.168.4.51:5005/camgrab:v4', [int]$N = 20000, [int]$Cycles = 2000)
$env:CONTAINERD_NAMESPACE = 'k8s.io'; $ctr = 'C:\Program Files\containerd\ctr.exe'
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes('C:\ke\usbtest\usb_enum_stress.py'))
$py = "import base64,sys;sys.argv=['s','$N','$Cycles'];exec(base64.b64decode('$b64'))"
& $ctr run --rm --device 'class://A5DCBF10-6530-11D2-901F-00C04FB951ED' $Image usbstress 'C:\py\python.exe' -c $py 2>&1
& $ctr containers rm usbstress 2>$null | Out-Null
