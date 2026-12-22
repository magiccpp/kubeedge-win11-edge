# Finds the containerd shim of the camgrab-usb pod; -Kill ends it (simulates a shim crash).
param([switch]$Kill)
$env:CONTAINERD_NAMESPACE = 'k8s.io'
$crictl = 'C:\Program Files\containerd\crictl.exe'
$sb = (& $crictl pods --name camgrab-usb --state ready -q 2>$null | Select-Object -First 1)
if (-not $sb) { 'no ready camgrab-usb sandbox'; exit 1 }
$sh = Get-CimInstance Win32_Process -Filter "Name='containerd-shim-runhcs-v1.exe'" | Where-Object { $_.CommandLine -match $sb }
"sandbox $($sb.Substring(0,12)) shim pid $($sh.ProcessId -join ',')"
if ($Kill -and $sh) { $sh | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; "$(Get-Date -Format T) shim killed" }
