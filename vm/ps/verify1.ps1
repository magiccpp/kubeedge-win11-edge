$env:CONTAINERD_NAMESPACE='k8s.io'
"--- hcsdiag"; hcsdiag list 2>&1 | Out-String
"--- pod http"
$ip = (crictl inspectp (crictl pods -q --state Ready | Select-Object -First 1) | ConvertFrom-Json).status.network.ip
"ip $ip"; (Invoke-WebRequest "http://${ip}:8080/" -UseBasicParsing -TimeoutSec 20).Content
"--- crictl stats"; crictl stats 2>&1 | Out-String
"--- processes in container (host view, SessionId != 0/1)"
Get-Process | Where-Object { $_.SI -gt 1 } | Sort-Object WS -Descending | Select-Object Name,Id,SI,@{n='WS_MB';e={[math]::Round($_.WS/1MB,1)}},@{n='Private_MB';e={[math]::Round($_.PrivateMemorySize64/1MB,1)}} | Format-Table -AutoSize | Out-String
$g = Get-Process | Where-Object { $_.SI -gt 1 } | Measure-Object WS,PrivateMemorySize64 -Sum
"total WS MB: {0:n0}  private MB: {1:n0}  procs: {2}" -f ($g[0].Sum/1MB),($g[1].Sum/1MB),$g[0].Count
