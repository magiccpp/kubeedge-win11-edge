# Cycles one port of a USB hub (IOCTL_USB_HUB_CYCLE_PORT): the hub driver removes the device and
# enumerates it again; the other ports are not touched.   usb-cycleport.ps1 -Port 13 [-Hub <instance id>]
param([int]$Port = 13, [string]$Hub = 'USB\ROOT_HUB30\4&338DE6A&0&0', [switch]$ShowOnly)
$nic = Get-NetAdapter -Physical | Where-Object Status -eq Up
foreach ($n in $nic) {
    $id = $n.PnPDeviceID; $chain = @($id)
    for ($i = 0; $i -lt 4 -and $id; $i++) { $id = (Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue).Data; if ($id) { $chain += $id } }
    "network adapter $($n.Name): $($chain -join ' <- ')"
}
if ($ShowOnly) { exit }
Add-Type @'
using System; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles;
public static class UsbHub {
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern SafeFileHandle CreateFileW(string n, uint a, uint s, IntPtr sa, uint c, uint f, IntPtr t);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool DeviceIoControl(SafeFileHandle h, uint code, uint[] i, int il, uint[] o, int ol, out int r, IntPtr ov);
  public static string Cycle(string path, uint port) {
    using (var h = CreateFileW(path, 0x40000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero)) {
      if (h.IsInvalid) return "open hub failed: " + Marshal.GetLastWin32Error();
      var b = new uint[] { port, 0 }; int r;
      if (!DeviceIoControl(h, 0x220444, b, 8, b, 8, out r, IntPtr.Zero)) return "cycle failed: " + Marshal.GetLastWin32Error();
      return "cycled port " + port + ", status 0x" + b[1].ToString("x"); } }
}
'@
$path = '\\?\' + ($Hub -replace '\\', '#') + '#{f18a0e88-c30c-11d0-8815-00a0c906bed8}'
[UsbHub]::Cycle($path, $Port)
Start-Sleep 8
Get-PnpDevice -PresentOnly | Where-Object InstanceId -match '^USB\\VID_(2676|0000)' | ForEach-Object { "  $($_.Status) $($_.InstanceId) $($_.FriendlyName)" }
