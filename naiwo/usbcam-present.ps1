# Is a USB3 Vision camera (default: Basler, VID 2676) attached right now, and when was it last seen?
param([string]$Vid = '2676')
$all = Get-PnpDevice | Where-Object { $_.InstanceId -match "VID_$Vid" }
if (-not $all) { "no device with VID $Vid known to Windows"; exit }
$all | ForEach-Object { "{0}  present={1}  status={2}  {3}" -f $_.InstanceId, $_.Present, $_.Status, $_.FriendlyName }
Get-WinEvent -FilterHashtable @{LogName = 'Microsoft-Windows-Kernel-PnP/Configuration'; StartTime = (Get-Date).AddDays(-8) } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match "VID_$Vid" } | Select-Object -First 3 | ForEach-Object { "$($_.TimeCreated.ToString('s')) [$($_.Id)] $(($_.Message -split "`n")[0])" }
