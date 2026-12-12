New-NetFirewallRule -DisplayName lab-offline-out -Direction Outbound -RemoteAddress 192.168.4.51 -Action Block | Out-Null
New-NetFirewallRule -DisplayName lab-offline-in -Direction Inbound -RemoteAddress 192.168.4.51 -Action Block | Out-Null
"blocked 192.168.4.51 at $(Get-Date -Format T)"
