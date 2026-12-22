# Re-enumerates USB devices that failed enumeration (VID_0000: "Set Address Failed" and the like), one
# port at a time and without touching the hub. Prints whether the camera (VID 2676) is there afterwards.
param([string]$Vid = '2676', [int]$Tries = 3)
function Cam { @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object InstanceId -match "^USB\\VID_$Vid") }
"before: camera present $([bool](Cam))"
for ($t = 1; $t -le $Tries -and -not (Cam); $t++) {
    $bad = @(Get-PnpDevice -PresentOnly | Where-Object InstanceId -match '^USB\\VID_0000')
    if (-not $bad) { 'no failed USB device present'; break }
    foreach ($b in $bad) {
        "try $t  $($b.InstanceId)  $($b.FriendlyName)"
        if ($t -eq 1) { (pnputil.exe /restart-device $b.InstanceId) | Where-Object { $_ } | Select-Object -Last 1 }
        else {
            (pnputil.exe /remove-device $b.InstanceId) | Where-Object { $_ } | Select-Object -Last 1
            Start-Sleep 2
            (pnputil.exe /scan-devices) | Where-Object { $_ } | Select-Object -Last 1
        }
    }
    for ($i = 0; $i -lt 10 -and -not (Cam); $i++) { Start-Sleep 1 }
}
"after:  camera present $([bool](Cam))"
Get-PnpDevice -PresentOnly | Where-Object InstanceId -match "^USB\\VID_($Vid|0000)" | ForEach-Object { "  $($_.Status) $($_.InstanceId) $($_.FriendlyName)" }
