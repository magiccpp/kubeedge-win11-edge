# State of the node's tunnel: services, who is connected to what, and the last Ghostunnel events.
param([int]$Events = 4, [int]$Minutes = 60)
"now $(Get-Date -Format s)"
foreach ($s in 'spire-agent', 'ghostunnel-10000', 'ghostunnel-10002', 'ghostunnel-10004', 'edgecore') {
    $w = Get-CimInstance Win32_Service -Filter "Name='$s'"
    $p = if ($w.ProcessId) { (Get-Process -Id $w.ProcessId).StartTime.ToString('s') } else { '-' }
    '{0,-17} {1,-8} pid {2,-6} since {3}  mem {4} MB' -f $s, $w.State, $w.ProcessId, $p, $(if ($w.ProcessId) { [int]((Get-Process -Id $w.ProcessId).WorkingSet64 / 1MB) })
}
'connections of edgecore and ghostunnel to the CloudCore ports:'
$ids = @(Get-Process edgecore, ghostunnel -ErrorAction SilentlyContinue | ForEach-Object Id)
Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $ids -contains $_.OwningProcess -and $_.RemotePort -in 10000, 10002, 10004, 11000, 11002, 11004 } |
    ForEach-Object { '  {0,-10} {1}:{2} -> {3}:{4}  since {5:s}' -f (Get-Process -Id $_.OwningProcess).ProcessName, $_.LocalAddress, $_.LocalPort, $_.RemoteAddress, $_.RemotePort, $_.CreationTime } | Sort-Object
if ($Events -gt 0) {
    'last ghostunnel events:'
    foreach ($p in 10000, 10002, 10004) {
        Get-WinEvent -FilterHashtable @{LogName = 'Application'; ProviderName = "ghostunnel-$p"; StartTime = (Get-Date).AddMinutes(-$Minutes) } -MaxEvents $Events -ErrorAction SilentlyContinue |
            Sort-Object TimeCreated | ForEach-Object { $m = ($_.Message -replace '\s+', ' ').Trim(); "  $p $($_.TimeCreated.ToString('T')) $($m.Substring(0, [math]::Min(230, $m.Length)))" }
    }
}
