# Show a USB device and its child interfaces: driver, status, compatible ids, interface GUIDs.
param([string]$Match = 'VID_2676')
$devs = Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -like "USB\*$Match*" }
foreach ($d in $devs) {
    "== $($d.InstanceId)"
    "   name=$($d.FriendlyName) class=$($d.Class) status=$($d.Status) problem=$($d.Problem)"
    foreach ($k in 'DEVPKEY_Device_Service','DEVPKEY_Device_DriverInfPath','DEVPKEY_Device_DriverProvider',
                   'DEVPKEY_Device_CompatibleIds','DEVPKEY_Device_Parent','DEVPKEY_Device_Children',
                   'DEVPKEY_Device_LocationInfo','DEVPKEY_Device_BusReportedDeviceDesc') {
        $p = Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName $k -ErrorAction SilentlyContinue
        if ($p -and $p.Data) { "   $($k -replace 'DEVPKEY_Device_',''): $($p.Data -join ' | ')" }
    }
    $rk = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($d.InstanceId)\Device Parameters"
    $g = (Get-ItemProperty $rk -ErrorAction SilentlyContinue).DeviceInterfaceGUIDs
    if ($g) { "   DeviceInterfaceGUIDs: $($g -join ' ')" }
}
