# Which TCP ports of the cloud host can this machine open? (gateway: 11000 11002 11004 18081 expected,
# CloudCore's own ports not, once ke-port-guard.sh is on)
param([string]$HostName = '192.168.4.51', [string]$HostV6 = '')
foreach ($h in @($HostName, $HostV6) | Where-Object { $_ }) {
    $jobs = foreach ($p in 10000, 10002, 10003, 10004, 11000, 11002, 11004, 18081) {
        $c = New-Object Net.Sockets.TcpClient ([Net.IPAddress]::Parse($h).AddressFamily)
        [pscustomobject]@{ Port = $p; Client = $c; Task = $c.ConnectAsync($h, $p) }
    }
    Start-Sleep 4
    "$h  " + (($jobs | ForEach-Object { "$($_.Port)=$(if ($_.Client.Connected) { 'open' } else { 'closed' })"; $_.Client.Dispose() }) -join ' ')
}
