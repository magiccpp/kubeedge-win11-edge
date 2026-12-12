$env:CONTAINERD_NAMESPACE='k8s.io'
crictl rmi 192.168.4.51:5005/edgeapp:v1 192.168.4.51:5005/edgeapp:v2 192.168.4.51:5005/ovms:2026.5.1 2>&1 | Out-String
crictl images 2>&1 | Out-String
(Get-Service containerd,edgecore | ft -a Name,Status | Out-String)
