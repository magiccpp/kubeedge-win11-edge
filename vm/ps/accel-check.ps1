"--- plugin log"; Get-Content C:\var\log\kubeedge\device-plugin.log -Tail 7
$f = Get-ChildItem C:\var\log\pods\default_ovms-accel-*\ovms\*.log | Sort-Object LastWriteTime | Select-Object -Last 1
"--- pod log"; Get-Content $f.FullName | Select-String 'ovms-start|AVAILABLE|error' | Select-Object -First 14 | ForEach-Object { ($_.Line -replace '^\S+ \S+ \S+ ','') }
"--- container devices spec"
$env:CONTAINERD_NAMESPACE='k8s.io'
$c = crictl ps -q --name ovms | ForEach-Object { $j = crictl inspect $_ | ConvertFrom-Json; if ($j.status.labels.'io.kubernetes.pod.name' -match 'accel') { $j } } | Select-Object -First 1
($c.info.runtimeSpec.windows.devices | ConvertTo-Json -Compress)
