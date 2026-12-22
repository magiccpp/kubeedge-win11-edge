# Why does Windows not see a USB camera? Devices with problems, hubs and controllers, recent USB events.
"boot $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToString('s')), now $(Get-Date -Format s)"
'-- present USB devices'
Get-PnpDevice -PresentOnly | Where-Object InstanceId -match '^USB' | ForEach-Object { '{0,-8} {1,-55} {2}' -f $_.Status, $_.InstanceId, $_.FriendlyName }
'-- controllers and hubs, power state'
Get-PnpDevice -PresentOnly -Class USB | Where-Object InstanceId -match '^PCI|ROOT_HUB' | ForEach-Object {
    $d = $_ | Get-PnpDeviceProperty -KeyName DEVPKEY_Device_PowerData -ErrorAction SilentlyContinue
    '{0,-8} {1}  D{2}' -f $_.Status, $_.FriendlyName, $(if ($d.Data) { [BitConverter]::ToInt32($d.Data, 4) - 1 } else { '?' }) }
'-- USB events since one hour before boot'
$from = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.AddHours(-2)
Get-WinEvent -FilterHashtable @{LogName = 'System'; StartTime = $from } -ErrorAction SilentlyContinue | Where-Object { $_.ProviderName -match 'USB|Kernel-PnP|UserModePowerService' -and $_.Message -match 'USB|2676' } |
    Select-Object -First 10 | ForEach-Object { "$($_.TimeCreated.ToString('s')) [$($_.ProviderName) $($_.Id)] $((($_.Message -replace '\s+', ' ')).Substring(0, [math]::Min(170, $_.Message.Length - 5)))" }
'-- last arrival / removal of the camera'
Get-PnpDevice | Where-Object InstanceId -match 'VID_2676&PID_BA02\\' | Get-PnpDeviceProperty -KeyName DEVPKEY_Device_LastArrivalDate, DEVPKEY_Device_LastRemovalDate, DEVPKEY_Device_LocationInfo, DEVPKEY_Device_Parent -ErrorAction SilentlyContinue | ForEach-Object { "$($_.KeyName) $($_.Data)" }
