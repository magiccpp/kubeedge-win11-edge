$env:CONTAINERD_NAMESPACE='k8s.io'
foreach ($p in (crictl pods -q --name edgeapp --state Ready)) {
  $ip = (crictl inspectp $p | ConvertFrom-Json).status.network.ip
  try { "$ip -> " + (Invoke-WebRequest "http://${ip}:8080/" -UseBasicParsing -TimeoutSec 10).Content } catch { "$ip -> ERR $($_.Exception.Message)" }
}
