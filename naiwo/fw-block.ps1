# Cuts this node off from TCP ports of the cloud host for a while (test of reconnects and offline time).
#   fw-block.ps1 -Port 10004 -Seconds 40          fw-block.ps1 -Port 18081,10000,10004 -Seconds 1260
param([string]$Port = '10004', [int]$Seconds = 40, [string]$Remote = '192.168.4.51')
$name = 'ke-test-block'
$ports = $Port -split '[ ,]+' | Where-Object { $_ }
Remove-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName $name -Direction Outbound -Action Block -Protocol TCP -RemoteAddress $Remote -RemotePort $ports | Out-Null
"$(Get-Date -Format T) blocked $Remote port(s) $($ports -join ',') for $Seconds s"
try { Start-Sleep $Seconds } finally { Remove-NetFirewallRule -DisplayName $name; "$(Get-Date -Format T) unblocked" }
