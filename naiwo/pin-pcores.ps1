# Pins all container processes (session id >= 2 = server silos) to the performance cores of a hybrid CPU.
# Windows otherwise runs them on the E-cores. Child processes inherit the affinity; the loop catches new containers.
#   pin-pcores.ps1            one pass, prints what it did
#   pin-pcores.ps1 -Loop 5    repeat every 5 s (used by the scheduled task lab-pin-pcores)
#   pin-pcores.ps1 -Unpin     give the containers all CPUs again
param([int]$Loop = 0, [switch]$Unpin)
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Topo {
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetLogicalProcessorInformationEx(int rel, IntPtr buf, ref int len);
  // returns {mask of the cores with the highest efficiency class, mask of all cores}
  public static long[] Masks() {
    int len = 0; GetLogicalProcessorInformationEx(0, IntPtr.Zero, ref len);
    IntPtr buf = Marshal.AllocHGlobal(len);
    try {
      if (!GetLogicalProcessorInformationEx(0, buf, ref len)) throw new Exception("GetLogicalProcessorInformationEx failed");
      int off = 0; byte best = 0; long p = 0, all = 0;
      while (off < len) {
        int size = Marshal.ReadInt32(buf, off + 4); byte eff = Marshal.ReadByte(buf, off + 9); long mask = Marshal.ReadInt64(buf, off + 32);
        all |= mask; if (eff > best) { best = eff; p = 0; } if (eff == best) p |= mask;
        off += size;
      }
      return new long[] { p, all };
    } finally { Marshal.FreeHGlobal(buf); }
  }
}
'@
$m = [Topo]::Masks(); $want = if ($Unpin) { $m[1] } else { $m[0] }
if ($m[0] -eq $m[1] -and -not $Unpin) { "all cores have the same efficiency class (mask 0x{0:x}): nothing to pin" -f $m[1]; exit 0 }
function Pass {
  $n = 0
  foreach ($p in Get-Process | Where-Object { $_.SI -ge 2 }) {
    try { if ([int64]$p.ProcessorAffinity -ne $want) { $p.ProcessorAffinity = [IntPtr]$want; $n++ } } catch { }   # protected or exited processes
  }
  $n
}
if ($Loop -gt 0) { while ($true) { [void](Pass); Start-Sleep $Loop } }
else {
  "P-core mask 0x{0:x}, all cores 0x{1:x}, target 0x{2:x}" -f $m[0], $m[1], $want
  "changed $(Pass) processes"
  Get-Process | Where-Object { $_.SI -ge 2 } | Group-Object SI | ForEach-Object {
    $main = ($_.Group | Sort-Object WS -Descending | Select-Object -First 1).Name
    $aff = ($_.Group | ForEach-Object { try { '0x{0:x}' -f [int64]$_.ProcessorAffinity } catch { 'denied' } } | Group-Object | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', '
    "  session $($_.Name) ($main): $aff" }
}
