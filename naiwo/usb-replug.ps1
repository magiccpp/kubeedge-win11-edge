# Simulates unplug/replug of a USB device by restarting it in PnP (disable + enable).
# usage: usb-replug.ps1 [-Match VID_2676] [-DownSeconds 5]
param([string]$Match = 'VID_2676', [int]$DownSeconds = 5)
$d = Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like "USB\*$Match*" -and $_.InstanceId -notmatch '&MI_' } | Select-Object -First 1
if (-not $d) { "no device matching $Match"; exit 1 }
"$(Get-Date -Format HH:mm:ss) disabling $($d.InstanceId)"
Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false
Start-Sleep $DownSeconds
Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false
Start-Sleep 2
"$(Get-Date -Format HH:mm:ss) enabled, status $((Get-PnpDevice -InstanceId $d.InstanceId).Status)"
