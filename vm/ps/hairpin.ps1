$env:CONTAINERD_NAMESPACE='k8s.io'
$c = crictl ps -q --name edgeapp | Select-Object -First 1
$ovmsip = (crictl inspectp (crictl pods -q --name ovms --state Ready | Select-Object -First 1) | ConvertFrom-Json).status.network.ip
foreach ($u in "http://192.168.122.98:8000/v2/health/ready","http://172.30.0.1:8000/v2/health/ready","http://${ovmsip}:8000/v2/health/ready") {
  crictl exec $c powershell -NoProfile -Command "try { `$r = Invoke-WebRequest '$u' -UseBasicParsing -TimeoutSec 6; '$u -> ' + `$r.StatusCode } catch { '$u -> ERR ' + `$_.Exception.Message }" 2>&1 | Out-String
}
crictl exec $c powershell -NoProfile -Command "ipconfig | Select-String 'IPv4|Mask|Gateway'; Get-NetIPInterface -AddressFamily IPv4 | ft -a InterfaceAlias,NlMtu" 2>&1 | Out-String
