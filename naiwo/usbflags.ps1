# PnP state of a USB device: status, problem code, reboot-pending flag, disabled flag.
param([string]$Match = 'VID_2676')
Get-PnpDevice | Where-Object { $_.InstanceId -like "USB\*$Match*" } | ForEach-Object {
    $id = $_.InstanceId
    $cf = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Enum\$id" -ErrorAction SilentlyContinue).ConfigFlags
    $rb = (Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_IsRebootRequired -ErrorAction SilentlyContinue).Data
    $ds = (Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_DevNodeStatus -ErrorAction SilentlyContinue).Data
    "{0}  present={1} status={2} problem={3} configFlags=0x{4:x} (bit0=disabled) rebootRequired={5} devNodeStatus=0x{6:x}" -f $id, $_.Present, $_.Status, $_.Problem, [int]$cf, $rb, [int]$ds
}
